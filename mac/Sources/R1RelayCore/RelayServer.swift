import Foundation
import Network
import R1Protocol

/// WebSocket front end for `RelayEngine`.
///
/// Listens on the loopback address only (REL-4): Tailscale Serve terminates HTTPS on the
/// Mac mini's Tailscale address and forwards to this port. Nothing here is reachable from
/// the local network or the public internet directly.
public final class RelayServer {
    public let engine = RelayEngine()
    private let queue = DispatchQueue(label: "r1.relay")
    private let host: String
    private let requestedPort: UInt16
    private var listener: NWListener?
    private var connections: [Int: NWConnection] = [:]
    private var nextID = 1
    private var timer: DispatchSourceTimer?

    /// Called with the bound port once the listener is ready.
    public var onReady: (UInt16) -> Void = { _ in }
    public var onFailure: (Error) -> Void = { _ in }

    public init(host: String = "127.0.0.1", port: UInt16) {
        self.host = host
        self.requestedPort = port
        engine.send = { [weak self] id, wire in self?.sendText(id, wire.json()) }
        engine.close = { [weak self] id in self?.drop(id, notifyEngine: true) }
    }

    public func start() throws {
        let ws = NWProtocolWebSocket.Options()
        ws.autoReplyPing = true
        ws.maximumMessageSize = 64 * 1024

        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        parameters.defaultProtocolStack.applicationProtocols.insert(ws, at: 0)
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(
            host: NWEndpoint.Host(host),
            port: NWEndpoint.Port(rawValue: requestedPort) ?? .any
        )

        let listener = try NWListener(using: parameters)
        self.listener = listener

        listener.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                self.onReady(listener.port?.rawValue ?? self.requestedPort)
            case .failed(let error):
                self.onFailure(error)
            default:
                break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            self?.accept(connection)
        }
        listener.start(queue: queue)

        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 1, repeating: 1)
        timer.setEventHandler { [weak self] in self?.engine.tick() }
        timer.resume()
        self.timer = timer
    }

    public func stop() {
        queue.sync {
            timer?.cancel()
            timer = nil
            listener?.cancel()
            listener = nil
            for (_, c) in connections { c.cancel() }
            connections.removeAll()
        }
    }

    private func accept(_ connection: NWConnection) {
        let id = nextID
        nextID += 1
        connections[id] = connection

        connection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                self.engine.connected(id)
                self.receive(id, connection)
            case .failed, .cancelled:
                self.drop(id, notifyEngine: true)
            default:
                break
            }
        }
        connection.start(queue: queue)
    }

    private func receive(_ id: Int, _ connection: NWConnection) {
        connection.receiveMessage { [weak self] data, context, _, error in
            guard let self, self.connections[id] != nil else { return }
            if error != nil {
                self.drop(id, notifyEngine: true)
                return
            }
            let metadata = context?.protocolMetadata(definition: NWProtocolWebSocket.definition)
                as? NWProtocolWebSocket.Metadata
            guard let metadata else {
                // No WebSocket frame: the peer closed the stream.
                self.drop(id, notifyEngine: true)
                return
            }
            switch metadata.opcode {
            case .text:
                if let data, let text = String(data: data, encoding: .utf8) {
                    self.engine.received(id, text: text)
                }
            case .close:
                self.drop(id, notifyEngine: true)
                return
            default:
                break
            }
            self.receive(id, connection)
        }
    }

    private func sendText(_ id: Int, _ text: String) {
        guard let connection = connections[id] else { return }
        let metadata = NWProtocolWebSocket.Metadata(opcode: .text)
        let context = NWConnection.ContentContext(identifier: "text", metadata: [metadata])
        connection.send(
            content: text.data(using: .utf8),
            contentContext: context,
            isComplete: true,
            completion: .contentProcessed { _ in }
        )
    }

    private func drop(_ id: Int, notifyEngine: Bool) {
        guard let connection = connections.removeValue(forKey: id) else { return }
        connection.stateUpdateHandler = nil
        connection.cancel()
        if notifyEngine { engine.disconnected(id) }
    }
}

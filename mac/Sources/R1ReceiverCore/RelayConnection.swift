import Foundation
import R1Protocol

/// The receiver's single outgoing WebSocket connection to the relay (MAC-9).
///
/// It never accepts incoming connections. When the link drops it reconnects on its own with
/// a short, capped back-off. All callbacks arrive on the main queue.
public final class RelayConnection: NSObject, URLSessionWebSocketDelegate {
    public var onOpen: () -> Void = {}
    public var onClose: () -> Void = {}
    public var onMessage: (Wire) -> Void = { _ in }

    public private(set) var isOpen = false

    private var session: URLSession!
    private var task: URLSessionWebSocketTask?
    private var url: URL?
    private var wantConnected = false
    private var backoff: TimeInterval = 0.5
    private var lastReceived = Date()
    private var generation = 0

    public override init() {
        super.init()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.waitsForConnectivity = false
        configuration.timeoutIntervalForRequest = 10
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: .main)
    }

    public func start(url: URL) {
        stop()
        self.url = url
        wantConnected = true
        backoff = 0.5
        connect()
    }

    public func stop() {
        wantConnected = false
        generation += 1
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        if isOpen {
            isOpen = false
            onClose()
        }
    }

    public func send(_ wire: Wire) {
        guard isOpen, let task else { return }
        task.send(.string(wire.json())) { _ in }
    }

    /// Drops the link when the relay has been silent for too long (CMD-7).
    public func dropIfSilent(longerThan seconds: TimeInterval) {
        if isOpen, Date().timeIntervalSince(lastReceived) > seconds {
            dropAndRetry(generation)
        }
    }

    private func connect() {
        guard wantConnected, let url else { return }
        generation += 1
        let current = generation
        let newTask = session.webSocketTask(with: url)
        task = newTask
        newTask.resume()
        receive(newTask, current)

        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
            guard let self, self.generation == current, !self.isOpen else { return }
            self.dropAndRetry(current)
        }
    }

    private func receive(_ task: URLSessionWebSocketTask, _ current: Int) {
        task.receive { [weak self] result in
            DispatchQueue.main.async {
                guard let self, self.generation == current else { return }
                switch result {
                case .success(let message):
                    self.lastReceived = Date()
                    if case .string(let text) = message, let wire = Wire.parse(text) {
                        self.onMessage(wire)
                    }
                    self.receive(task, current)
                case .failure:
                    self.dropAndRetry(current)
                }
            }
        }
    }

    private func dropAndRetry(_ current: Int) {
        guard current == generation else { return }
        generation += 1 // makes callbacks of the old task no-ops
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        if isOpen {
            isOpen = false
            onClose()
        }
        guard wantConnected else { return }
        let delay = backoff
        backoff = min(backoff * 2, 5)
        let scheduled = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.generation == scheduled else { return }
            self.connect()
        }
    }

    // MARK: URLSessionWebSocketDelegate

    public func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didOpenWithProtocol protocol: String?
    ) {
        guard webSocketTask === task else { return }
        isOpen = true
        backoff = 0.5
        lastReceived = Date()
        onOpen()
    }

    public func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didCloseWith closeCode: URLSessionWebSocketTask.CloseCode,
        reason: Data?
    ) {
        guard webSocketTask === task else { return }
        dropAndRetry(generation)
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard task === self.task else { return }
        dropAndRetry(generation)
    }
}

/// Turns the configured relay address into the WebSocket URL the apps use:
/// `https://host` → `wss://host/ws`, `https://host/r1` → `wss://host/r1/ws`.
public func relayWebSocketURL(origin: String) -> URL? {
    let trimmed = origin.trimmingCharacters(in: .whitespacesAndNewlines)
    guard var components = URLComponents(string: trimmed), let scheme = components.scheme,
          components.host != nil
    else { return nil }
    switch scheme.lowercased() {
    case "https", "wss": components.scheme = "wss"
    case "http", "ws": components.scheme = "ws"
    default: return nil
    }
    var path = components.path
    while path.hasSuffix("/") { path.removeLast() }
    components.path = path + "/ws"
    components.query = nil
    components.fragment = nil
    return components.url
}

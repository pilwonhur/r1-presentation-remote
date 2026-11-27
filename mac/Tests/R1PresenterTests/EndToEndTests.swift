import XCTest
import R1Protocol
import R1RelayCore
@testable import R1ReceiverCore

/// A stand-in for the Even Hub app: a bare WebSocket client that speaks the phone side.
final class PhoneClient: NSObject, URLSessionWebSocketDelegate {
    private var session: URLSession!
    private var task: URLSessionWebSocketTask?
    private(set) var received: [Wire] = []
    private(set) var isOpen = false

    override init() {
        super.init()
        session = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: .main)
    }

    func connect(_ url: URL) {
        let task = session.webSocketTask(with: url)
        self.task = task
        task.resume()
        listen(task)
    }

    func close() {
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        isOpen = false
    }

    func send(_ type: String, _ build: (inout Wire) -> Void = { _ in }) {
        var wire = Wire(type)
        build(&wire)
        task?.send(.string(wire.json())) { _ in }
    }

    func last(_ type: String) -> Wire? { received.last(where: { $0.t == type }) }
    func all(_ type: String) -> [Wire] { received.filter { $0.t == type } }

    private func listen(_ task: URLSessionWebSocketTask) {
        task.receive { [weak self] result in
            DispatchQueue.main.async {
                guard let self, task === self.task else { return }
                if case .success(.string(let text)) = result, let wire = Wire.parse(text) {
                    self.received.append(wire)
                    self.listen(task)
                }
            }
        }
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
        isOpen = true
    }
}

/// Runs the real relay server, the real receiver connection and engine, and a phone client
/// over real WebSockets on the loopback address. Only PowerPoint is replaced by a fake.
final class EndToEndTests: XCTestCase {
    var server: RelayServer!
    var port: UInt16 = 0

    override func setUpWithError() throws {
        server = RelayServer(port: 0)
        let ready = expectation(description: "relay listening")
        server.onReady = { [unowned self] bound in
            self.port = bound
            ready.fulfill()
        }
        try server.start()
        wait(for: [ready], timeout: 5)
    }

    override func tearDown() {
        server.stop()
    }

    func waitUntil(_ what: String, timeout: TimeInterval = 5, _ condition: () -> Bool,
                   file: StaticString = #filePath, line: UInt = #line) {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline, !condition() {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        XCTAssertTrue(condition(), "timed out waiting for: \(what)", file: file, line: line)
    }

    struct MacSide {
        let controller = FakeSlideController()
        let connection = RelayConnection()
        let engine: ReceiverEngine

        init(name: String, url: URL) {
            engine = ReceiverEngine(controller: controller, macName: name)
            let engine = engine, connection = connection
            engine.send = { connection.send($0) }
            connection.onOpen = { engine.relayConnected() }
            connection.onClose = { engine.relayDisconnected() }
            connection.onMessage = { engine.received($0) }
            connection.start(url: url)
        }
    }

    var url: URL { relayWebSocketURL(origin: "http://127.0.0.1:\(port)")! }

    func pairedPhone(with mac: MacSide) -> (phone: PhoneClient, sid: String, secret: String) {
        mac.engine.requestPairCode()
        waitUntil("pair code shown on the Mac") { mac.engine.state.pairCode != nil }

        let phone = PhoneClient()
        phone.connect(url)
        waitUntil("phone socket open") { phone.isOpen }
        phone.send(T.phoneHello) { $0.name = "Test Phone" }
        waitUntil("phone welcomed") { phone.last(T.welcome) != nil }
        let code = mac.engine.state.pairCode!
        phone.send(T.pairJoin) { $0.code = code; $0.name = "Test Phone" }
        waitUntil("phone paired") { phone.last(T.pairOK) != nil }
        waitUntil("mac sees the session") { mac.engine.state.sessionID != nil }
        let ok = phone.last(T.pairOK)!
        return (phone, ok.sid!, ok.secret!)
    }

    func tap(_ phone: PhoneClient, sid: String, seq: Int64, action: String = "next") {
        phone.send(T.cmd) {
            $0.sid = sid
            $0.seq = seq
            $0.action = action
            $0.sentAt = wallClockMs()
        }
    }

    func testTapTravelsFromPhoneThroughRelayToTheShowAndBack() {
        let mac = MacSide(name: "Presenter Mac", url: url)
        waitUntil("mac connected to relay") { mac.engine.state.relayOnline }
        let (phone, sid, _) = pairedPhone(with: mac)

        XCTAssertEqual(phone.last(T.pairOK)?.macName, "Presenter Mac")
        XCTAssertEqual(mac.engine.state.phoneName, "Test Phone")
        waitUntil("phone told the show is ready") { phone.last(T.macStatus)?.show == "ready" }

        tap(phone, sid: sid, seq: 1, action: "next")
        waitUntil("ack for tap 1") { phone.all(T.ack).count == 1 }
        tap(phone, sid: sid, seq: 2, action: "prev")
        waitUntil("ack for tap 2") { phone.all(T.ack).count == 2 }

        XCTAssertEqual(mac.controller.performed, [.next, .prev])
        let ack = phone.all(T.ack)[0]
        XCTAssertEqual(ack.status, "executed")
        XCTAssertEqual(ack.seq, 1)
        XCTAssertNotNil(ack.relayAt)
        XCTAssertNotNil(ack.macAt)
        XCTAssertNotNil(ack.doneAt)

        // The same tap sent again is answered but does not move the slide (CMD-3).
        tap(phone, sid: sid, seq: 2, action: "prev")
        waitUntil("ack for repeated tap") { phone.all(T.ack).count == 3 }
        XCTAssertEqual(mac.controller.performed, [.next, .prev])

        mac.connection.stop()
        phone.close()
    }

    func testEndingTheSessionOnTheMacStopsTheRing() {
        let mac = MacSide(name: "Presenter Mac", url: url)
        waitUntil("mac connected to relay") { mac.engine.state.relayOnline }
        let (phone, sid, _) = pairedPhone(with: mac)

        mac.engine.endSession()
        waitUntil("phone told the session ended") { phone.last(T.sessionEnded) != nil }

        tap(phone, sid: sid, seq: 1)
        waitUntil("tap refused") { phone.last(T.ack)?.reason == Reason.sessionEnded }
        XCTAssertTrue(mac.controller.performed.isEmpty)

        mac.connection.stop()
        phone.close()
    }

    func testMacDroppingOutAndReturningKeepsTheSessionWithoutReplayingTaps() {
        let mac = MacSide(name: "Presenter Mac", url: url)
        waitUntil("mac connected to relay") { mac.engine.state.relayOnline }
        let (phone, sid, _) = pairedPhone(with: mac)

        // Cut the Mac's link; the receiver reconnects by itself.
        mac.connection.dropIfSilent(longerThan: -1)
        waitUntil("phone told the Mac is away") { phone.last(T.peer)?.macOnline == false }
        tap(phone, sid: sid, seq: 1)
        waitUntil("tap refused while away") { phone.last(T.ack)?.reason == Reason.macOffline }

        waitUntil("mac back and session resumed", timeout: 8) {
            mac.engine.state.relayOnline && phone.last(T.peer)?.macOnline == true
        }
        XCTAssertEqual(mac.engine.state.sessionID, sid, "no new code is needed after a drop")
        XCTAssertTrue(mac.controller.performed.isEmpty, "the tap made while away must not be replayed")

        tap(phone, sid: sid, seq: 2)
        waitUntil("new tap works") { phone.all(T.ack).contains { $0.seq == 2 && $0.status == "executed" } }
        XCTAssertEqual(mac.controller.performed, [.next])

        mac.connection.stop()
        phone.close()
    }

    func testCodeControlsOnlyTheMacThatShowedIt() {
        let macA = MacSide(name: "Mac A", url: url)
        let macB = MacSide(name: "Mac B", url: url)
        waitUntil("both macs connected") { macA.engine.state.relayOnline && macB.engine.state.relayOnline }
        macA.engine.requestPairCode()
        waitUntil("mac A has a code") { macA.engine.state.pairCode != nil }

        let (phone, sid, _) = pairedPhone(with: macB)
        XCTAssertEqual(phone.last(T.pairOK)?.macName, "Mac B")

        tap(phone, sid: sid, seq: 1)
        waitUntil("ack") { phone.all(T.ack).count == 1 }
        XCTAssertEqual(macB.controller.performed, [.next])
        XCTAssertTrue(macA.controller.performed.isEmpty)

        macA.connection.stop()
        macB.connection.stop()
        phone.close()
    }
}

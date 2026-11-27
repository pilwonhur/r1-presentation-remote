import XCTest
@testable import R1ReceiverCore
import R1Protocol

final class FakeSlideController: SlideController {
    var performed: [SlideAction] = []
    var outcome: SlideOutcome = .executed
    var status: ShowStatus = .ready

    func perform(_ action: SlideAction) -> SlideOutcome {
        performed.append(action)
        return outcome
    }

    func showStatus() -> ShowStatus { status }
}

final class ReceiverEngineTests: XCTestCase {
    var controller: FakeSlideController!
    var engine: ReceiverEngine!
    var sent: [Wire] = []
    var clock: Int64 = 5_000_000

    override func setUp() {
        controller = FakeSlideController()
        engine = ReceiverEngine(controller: controller, macName: "Test Mac")
        sent = []
        clock = 5_000_000
        engine.nowMs = { [unowned self] in self.clock }
        engine.send = { [unowned self] in self.sent.append($0) }
    }

    func startSession(sid: String = "s1") {
        engine.relayConnected()
        var welcome = Wire(T.welcome)
        welcome.now = clock // relay and local clocks agree in these tests unless stated
        engine.received(welcome)
        var start = Wire(T.sessionStart)
        start.sid = sid
        start.secret = "mac-secret"
        start.name = "Test Phone"
        engine.received(start)
        sent.removeAll()
    }

    func command(sid: String = "s1", seq: Int64, action: String = "next", sentAt: Int64? = nil) {
        var cmd = Wire(T.cmd)
        cmd.sid = sid
        cmd.seq = seq
        cmd.action = action
        cmd.sentAt = sentAt ?? clock
        cmd.relayAt = clock
        engine.received(cmd)
    }

    var acks: [Wire] { sent.filter { $0.t == T.ack } }

    func testHelloCarriesNameAndNoSessionAtFirst() {
        engine.relayConnected()
        XCTAssertEqual(sent.first?.t, T.macHello)
        XCTAssertEqual(sent.first?.name, "Test Mac")
        XCTAssertNil(sent.first?.sid)
    }

    func testReconnectResumesWithTheSessionSecret() {
        startSession()
        engine.relayDisconnected()
        engine.relayConnected()
        let hello = sent.last(where: { $0.t == T.macHello })
        XCTAssertEqual(hello?.sid, "s1")
        XCTAssertEqual(hello?.secret, "mac-secret")
    }

    func testOneTapMovesOneStep() {
        startSession()
        command(seq: 1, action: "next")
        command(seq: 2, action: "prev")
        XCTAssertEqual(controller.performed, [.next, .prev])
        XCTAssertEqual(acks.map(\.status), ["executed", "executed"])
        XCTAssertEqual(engine.state.handledCount, 2)
    }

    func testRepeatedCommandIsAnsweredButNotRunAgain() {
        startSession()
        command(seq: 1)
        command(seq: 1)
        command(seq: 1)
        XCTAssertEqual(controller.performed, [.next], "the same tap must never advance twice")
        XCTAssertEqual(acks.count, 3)
        XCTAssertEqual(Set(acks.map(\.status)), ["executed"])
    }

    func testOlderCommandIsRejectedAsDuplicate() {
        startSession()
        command(seq: 5)
        command(seq: 3)
        XCTAssertEqual(controller.performed, [.next])
        XCTAssertEqual(acks.last?.reason, Reason.duplicate)
    }

    func testLateCommandIsNotRunAndStaysRejectedWhenRepeated() {
        startSession()
        command(seq: 1, sentAt: clock - R1Config.commandTTLMs - 1)
        XCTAssertEqual(acks.last?.reason, Reason.expired)
        command(seq: 1, sentAt: clock) // same tap resent with a fresh time
        XCTAssertTrue(controller.performed.isEmpty, "an expired tap must not run later")
        XCTAssertEqual(acks.last?.reason, Reason.expired)
    }

    func testCommandAgeUsesTheRelayClockNotTheLocalOne() {
        engine.relayConnected()
        // This Mac's clock is 90 s behind the relay's.
        var welcome = Wire(T.welcome)
        welcome.now = clock + 90_000
        engine.received(welcome)
        var start = Wire(T.sessionStart)
        start.sid = "s1"
        start.secret = "x"
        engine.received(start)
        sent.removeAll()

        command(seq: 1, sentAt: clock + 90_000 - 200) // 200 ms old in relay time
        XCTAssertEqual(controller.performed, [.next])
        command(seq: 2, sentAt: clock + 90_000 - 1_500) // 1.5 s old in relay time
        XCTAssertEqual(controller.performed, [.next])
        XCTAssertEqual(acks.last?.reason, Reason.expired)
    }

    func testCommandOfAnotherSessionIsRejected() {
        startSession(sid: "s1")
        command(sid: "other", seq: 1)
        XCTAssertTrue(controller.performed.isEmpty)
        XCTAssertEqual(acks.last?.reason, Reason.sessionEnded)
    }

    func testNoCommandRunsAfterTheSessionIsEnded() {
        startSession()
        engine.endSession()
        XCTAssertTrue(sent.contains { $0.t == T.sessionEnd })
        command(seq: 1)
        XCTAssertTrue(controller.performed.isEmpty)
        XCTAssertEqual(acks.last?.reason, Reason.sessionEnded)
        XCTAssertNil(engine.state.sessionID)
    }

    func testNoCommandRunsWithoutASession() {
        engine.relayConnected()
        command(seq: 1)
        XCTAssertTrue(controller.performed.isEmpty)
    }

    func testUnknownActionIsRejected() {
        startSession()
        command(seq: 1, action: "quit")
        XCTAssertTrue(controller.performed.isEmpty)
        XCTAssertEqual(acks.last?.reason, Reason.badRequest)
    }

    func testControllerRefusalIsReportedWithItsReason() {
        startSession()
        controller.outcome = .rejected(Reason.noShow)
        command(seq: 1)
        XCTAssertEqual(acks.last?.status, "rejected")
        XCTAssertEqual(acks.last?.reason, Reason.noShow)
        XCTAssertEqual(engine.state.show, .noShow)

        controller.outcome = .rejected(Reason.permission)
        command(seq: 2)
        XCTAssertEqual(acks.last?.reason, Reason.permission)
    }

    func testNewSessionStartsNumberingAgain() {
        startSession(sid: "s1")
        command(sid: "s1", seq: 9)
        startSession(sid: "s2")
        command(sid: "s2", seq: 1)
        XCTAssertEqual(controller.performed, [.next, .next])
    }

    func testShowStatusIsSentOnceUntilItChanges() {
        startSession()
        // startSession cleared the status sent at session start; force a fresh report.
        controller.status = .noShow
        engine.refreshShowStatus()
        engine.refreshShowStatus()
        XCTAssertEqual(sent.filter { $0.t == T.macStatus }.map(\.show), ["no_show"])
        controller.status = .ready
        engine.refreshShowStatus()
        XCTAssertEqual(sent.filter { $0.t == T.macStatus }.map(\.show), ["no_show", "ready"])
    }

    func testQueryReturnsTheLastResult() {
        startSession()
        command(seq: 4)
        var query = Wire(T.query)
        query.sid = "s1"
        engine.received(query)
        let last = sent.last(where: { $0.t == T.last })
        XCTAssertEqual(last?.seq, 4)
        XCTAssertEqual(last?.status, "executed")
    }

    func testPairCodeLifecycle() {
        engine.relayConnected()
        engine.requestPairCode()
        XCTAssertTrue(sent.contains { $0.t == T.pairOpen })
        var code = Wire(T.pairCode)
        code.code = "123456"
        code.ttlMs = 120_000
        engine.received(code)
        XCTAssertEqual(engine.state.pairCode, "123456")
        var closed = Wire(T.pairClosed)
        closed.reason = "expired"
        engine.received(closed)
        XCTAssertNil(engine.state.pairCode)
        XCTAssertEqual(engine.state.pairNotice, "expired")
    }

    func testRelayWebSocketURL() {
        XCTAssertEqual(relayWebSocketURL(origin: "https://relay.example.ts.net")?.absoluteString,
                       "wss://relay.example.ts.net/ws")
        XCTAssertEqual(relayWebSocketURL(origin: " http://127.0.0.1:8787 ")?.absoluteString,
                       "ws://127.0.0.1:8787/ws")
        XCTAssertEqual(relayWebSocketURL(origin: "https://relay.example.ts.net/r1/")?.absoluteString,
                       "wss://relay.example.ts.net/r1/ws")
        XCTAssertNil(relayWebSocketURL(origin: "relay.example.ts.net"))
        XCTAssertNil(relayWebSocketURL(origin: "ftp://relay.example.ts.net"))
    }
}

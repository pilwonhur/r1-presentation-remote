import XCTest
@testable import R1RelayCore
import R1Protocol

/// Drives the relay logic directly with a fake clock and captured output.
final class RelayEngineTests: XCTestCase {
    var engine: RelayEngine!
    var clock: Int64 = 1_000_000
    var sent: [(to: Int, wire: Wire)] = []
    var closed: [Int] = []
    var codes: [String] = []
    var tokenCounter = 0

    let mac = 1
    let phone = 2

    override func setUp() {
        engine = RelayEngine()
        clock = 1_000_000
        sent = []
        closed = []
        codes = ["111111", "222222", "333333", "444444"]
        tokenCounter = 0
        engine.now = { [unowned self] in self.clock }
        engine.send = { [unowned self] id, wire in self.sent.append((id, wire)) }
        engine.close = { [unowned self] id in self.closed.append(id) }
        engine.makeCode = { [unowned self] in self.codes.removeFirst() }
        engine.makeToken = { [unowned self] in
            self.tokenCounter += 1
            return String(format: "token%027d", self.tokenCounter)
        }
    }

    // MARK: Helpers

    func feed(_ id: Int, _ build: (inout Wire) -> Void, type: String) {
        var w = Wire(type)
        build(&w)
        engine.received(id, text: w.json())
    }

    func last(to id: Int, type: String) -> Wire? {
        sent.last(where: { $0.to == id && $0.wire.t == type })?.wire
    }

    func count(to id: Int, type: String) -> Int {
        sent.filter { $0.to == id && $0.wire.t == type }.count
    }

    /// Connects a Mac and a phone and pairs them. Returns (sid, macSecret, phoneSecret).
    @discardableResult
    func pair(mac: Int = 1, phone: Int = 2) -> (sid: String, macSecret: String, phoneSecret: String) {
        engine.connected(mac)
        engine.connected(phone)
        feed(mac, { $0.name = "Test Mac" }, type: T.macHello)
        feed(phone, { $0.name = "Test Phone" }, type: T.phoneHello)
        feed(mac, { _ in }, type: T.pairOpen)
        let code = last(to: mac, type: T.pairCode)!.code!
        feed(phone, { $0.code = code; $0.name = "Test Phone" }, type: T.pairJoin)
        let ok = last(to: phone, type: T.pairOK)!
        let start = last(to: mac, type: T.sessionStart)!
        return (ok.sid!, start.secret!, ok.secret!)
    }

    func sendCommand(_ sid: String, seq: Int64, action: String = "next", from id: Int = 2, sentAt: Int64? = nil) {
        feed(id, {
            $0.sid = sid
            $0.seq = seq
            $0.action = action
            $0.sentAt = sentAt ?? self.clock
        }, type: T.cmd)
    }

    // MARK: Pairing

    func testPairingGivesBothSidesTheSameSessionAndDifferentSecrets() {
        let s = pair()
        XCTAssertEqual(last(to: mac, type: T.sessionStart)?.sid, s.sid)
        XCTAssertEqual(last(to: phone, type: T.pairOK)?.macName, "Test Mac")
        XCTAssertEqual(last(to: mac, type: T.sessionStart)?.name, "Test Phone")
        XCTAssertNotEqual(s.macSecret, s.phoneSecret)
        XCTAssertEqual(engine.sessionCount, 1)
        XCTAssertEqual(engine.openCodeCount, 0, "a code is single use")
    }

    func testCodeCannotBeUsedTwice() {
        pair()
        engine.connected(3)
        feed(3, { _ in }, type: T.phoneHello)
        feed(3, { $0.code = "111111" }, type: T.pairJoin)
        XCTAssertEqual(last(to: 3, type: T.pairFail)?.reason, "bad_code")
    }

    func testCodeExpiresAfterItsLifetime() {
        engine.connected(mac)
        engine.connected(phone)
        feed(mac, { _ in }, type: T.macHello)
        feed(phone, { _ in }, type: T.phoneHello)
        feed(mac, { _ in }, type: T.pairOpen)
        clock += R1Config.pairCodeTTLMs + 1
        engine.tick()
        XCTAssertEqual(last(to: mac, type: T.pairClosed)?.reason, "expired")
        feed(phone, { $0.code = "111111" }, type: T.pairJoin)
        XCTAssertEqual(last(to: phone, type: T.pairFail)?.reason, "bad_code")
        XCTAssertEqual(engine.sessionCount, 0)
    }

    func testFiveWrongCodesDiscardTheOpenCodeAndLockThePhone() {
        engine.connected(mac)
        engine.connected(phone)
        feed(mac, { _ in }, type: T.macHello)
        feed(phone, { _ in }, type: T.phoneHello)
        feed(mac, { _ in }, type: T.pairOpen)
        for _ in 0..<R1Config.pairCodeMaxFailures {
            feed(phone, { $0.code = "000000" }, type: T.pairJoin)
        }
        XCTAssertEqual(last(to: mac, type: T.pairClosed)?.reason, "locked")
        XCTAssertEqual(engine.openCodeCount, 0)
        // Even the right code no longer works for this phone connection.
        feed(phone, { $0.code = "111111" }, type: T.pairJoin)
        XCTAssertEqual(last(to: phone, type: T.pairFail)?.reason, "locked")
        XCTAssertEqual(engine.sessionCount, 0)
    }

    func testOnlyTheMacThatShowedTheCodeIsPaired() {
        engine.connected(1)
        engine.connected(5)
        engine.connected(phone)
        feed(1, { $0.name = "Mac A" }, type: T.macHello)
        feed(5, { $0.name = "Mac B" }, type: T.macHello)
        feed(phone, { _ in }, type: T.phoneHello)
        feed(1, { _ in }, type: T.pairOpen) // 111111
        feed(5, { _ in }, type: T.pairOpen) // 222222
        feed(phone, { $0.code = "222222" }, type: T.pairJoin)
        XCTAssertEqual(last(to: phone, type: T.pairOK)?.macName, "Mac B")
        XCTAssertNotNil(last(to: 5, type: T.sessionStart))
        XCTAssertNil(last(to: 1, type: T.sessionStart))

        let sid = last(to: phone, type: T.pairOK)!.sid!
        sendCommand(sid, seq: 1)
        XCTAssertEqual(count(to: 5, type: T.cmd), 1)
        XCTAssertEqual(count(to: 1, type: T.cmd), 0, "the other Mac must never be controlled")
    }

    func testNewPairingEndsThePreviousSession() {
        let first = pair()
        engine.connected(3)
        feed(3, { _ in }, type: T.phoneHello)
        feed(mac, { _ in }, type: T.pairOpen) // 222222
        feed(3, { $0.code = "222222" }, type: T.pairJoin)
        XCTAssertEqual(last(to: phone, type: T.sessionEnded)?.reason, "replaced")
        XCTAssertEqual(engine.sessionCount, 1)

        sendCommand(first.sid, seq: 1, from: phone)
        XCTAssertEqual(last(to: phone, type: T.ack)?.reason, Reason.sessionEnded)
        XCTAssertEqual(count(to: mac, type: T.cmd), 0)
    }

    // MARK: Commands

    func testCommandIsForwardedOnceWithValidatedFields() {
        let s = pair()
        sendCommand(s.sid, seq: 1, action: "next")
        let forwarded = last(to: mac, type: T.cmd)
        XCTAssertEqual(forwarded?.seq, 1)
        XCTAssertEqual(forwarded?.action, "next")
        XCTAssertEqual(forwarded?.relayAt, clock)
        XCTAssertNil(forwarded?.secret)
        XCTAssertEqual(count(to: mac, type: T.cmd), 1)
    }

    func testUnknownActionIsRejected() {
        let s = pair()
        sendCommand(s.sid, seq: 1, action: "open_url")
        XCTAssertEqual(last(to: phone, type: T.ack)?.reason, Reason.badRequest)
        XCTAssertEqual(count(to: mac, type: T.cmd), 0)
    }

    func testLateCommandIsRejectedNotForwarded() {
        let s = pair()
        sendCommand(s.sid, seq: 1, sentAt: clock - R1Config.commandTTLMs - 1)
        XCTAssertEqual(last(to: phone, type: T.ack)?.reason, Reason.expired)
        XCTAssertEqual(count(to: mac, type: T.cmd), 0)
    }

    func testCommandWhileMacIsAwayIsRejectedAndNotReplayedLater() {
        let s = pair()
        engine.disconnected(mac)
        XCTAssertEqual(last(to: phone, type: T.peer)?.macOnline, false)
        sendCommand(s.sid, seq: 1)
        XCTAssertEqual(last(to: phone, type: T.ack)?.reason, Reason.macOffline)

        // The Mac comes back and resumes: nothing that was sent meanwhile reaches it.
        engine.connected(7)
        feed(7, { $0.sid = s.sid; $0.secret = s.macSecret }, type: T.macHello)
        XCTAssertEqual(last(to: 7, type: T.sessionResumed)?.sid, s.sid)
        XCTAssertEqual(last(to: phone, type: T.peer)?.macOnline, true)
        XCTAssertEqual(count(to: 7, type: T.cmd), 0)

        sendCommand(s.sid, seq: 2)
        XCTAssertEqual(last(to: 7, type: T.cmd)?.seq, 2)
    }

    func testCommandFromAnUnpairedPhoneIsRejected() {
        let s = pair()
        engine.connected(9)
        feed(9, { _ in }, type: T.phoneHello)
        sendCommand(s.sid, seq: 1, from: 9)
        XCTAssertEqual(last(to: 9, type: T.ack)?.reason, Reason.sessionEnded)
        XCTAssertEqual(count(to: mac, type: T.cmd), 0)
    }

    func testAMacCannotSendCommands() {
        let s = pair()
        engine.connected(9)
        feed(9, { _ in }, type: T.macHello)
        sendCommand(s.sid, seq: 1, from: 9)
        XCTAssertEqual(count(to: mac, type: T.cmd), 0)
    }

    func testAckIsPassedBackToThePhone() {
        let s = pair()
        sendCommand(s.sid, seq: 1)
        feed(mac, { $0.sid = s.sid; $0.seq = 1; $0.status = "executed"; $0.macAt = 5; $0.doneAt = 9 }, type: T.ack)
        let ack = last(to: phone, type: T.ack)
        XCTAssertEqual(ack?.status, "executed")
        XCTAssertEqual(ack?.seq, 1)
        XCTAssertEqual(ack?.doneAt, 9)
    }

    // MARK: Session lifetime

    func testResumeNeedsTheRightSecret() {
        let s = pair()
        engine.disconnected(phone)
        engine.connected(8)
        feed(8, { $0.sid = s.sid; $0.secret = s.macSecret }, type: T.phoneHello) // wrong role's secret
        XCTAssertEqual(last(to: 8, type: T.sessionEnded)?.reason, "unknown")

        engine.connected(9)
        feed(9, { $0.sid = s.sid; $0.secret = s.phoneSecret }, type: T.phoneHello)
        XCTAssertEqual(last(to: 9, type: T.sessionResumed)?.macOnline, true)
        sendCommand(s.sid, seq: 1, from: 9)
        XCTAssertEqual(count(to: mac, type: T.cmd), 1)
    }

    func testEndingFromTheMacStopsFurtherCommands() {
        let s = pair()
        feed(mac, { _ in }, type: T.sessionEnd)
        XCTAssertEqual(last(to: phone, type: T.sessionEnded)?.reason, "peer")
        sendCommand(s.sid, seq: 1)
        XCTAssertEqual(last(to: phone, type: T.ack)?.reason, Reason.sessionEnded)
        XCTAssertEqual(count(to: mac, type: T.cmd), 0)
    }

    func testSessionExpiresAfterMaximumLifetime() {
        let s = pair()
        clock += R1Config.sessionMaxAgeMs + 1
        // Keep both connections alive so only the session's age matters.
        feed(mac, { _ in }, type: T.ping)
        feed(phone, { _ in }, type: T.ping)
        engine.tick()
        XCTAssertEqual(last(to: phone, type: T.sessionEnded)?.reason, "expired")
        XCTAssertEqual(last(to: mac, type: T.sessionEnded)?.reason, "expired")
        sendCommand(s.sid, seq: 1)
        XCTAssertEqual(count(to: mac, type: T.cmd), 0)
    }

    // MARK: Housekeeping

    func testSilentConnectionsAreDropped() {
        pair()
        clock += R1Config.heartbeatIntervalMs * (R1Config.heartbeatMissLimit + 1) + 1
        engine.tick()
        XCTAssertTrue(closed.contains(mac))
        XCTAssertTrue(closed.contains(phone))
    }

    func testConnectionThatNeverSaysHelloIsDropped() {
        engine.connected(4)
        clock += R1Config.helloTimeoutMs + 1
        engine.tick()
        XCTAssertEqual(closed, [4])
    }

    func testMalformedAndOversizedInputIsRefused() {
        engine.connected(4)
        engine.received(4, text: "not json")
        XCTAssertEqual(last(to: 4, type: T.error)?.reason, Reason.badRequest)
        engine.received(4, text: "{\"t\":\"cmd\",\"seq\":\"1\"}") // wrong field type
        XCTAssertEqual(count(to: 4, type: T.error), 2)
        engine.received(4, text: String(repeating: "x", count: R1Config.maxMessageBytes + 1))
        XCTAssertEqual(count(to: 4, type: T.error), 3)
    }

    func testPingIsAnsweredWithRelayTime() {
        engine.connected(4)
        feed(4, { $0.id = 7; $0.at = 123 }, type: T.ping)
        let pong = last(to: 4, type: T.pong)
        XCTAssertEqual(pong?.id, 7)
        XCTAssertEqual(pong?.at, 123)
        XCTAssertEqual(pong?.now, clock)
    }
}

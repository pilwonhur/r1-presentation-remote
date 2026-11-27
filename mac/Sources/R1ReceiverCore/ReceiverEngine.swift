import Foundation
import R1Protocol

public enum SlideAction: String {
    case next
    case prev
}

public enum SlideOutcome: Equatable {
    case executed
    /// Reason is one of `Reason.*` (no_show, ambiguous, permission, error).
    case rejected(String)
}

public enum ShowStatus: String {
    case ready
    case noShow = "no_show"
    case ambiguous
    case permission
    case notRunning = "not_running"
    case error
}

/// Whatever actually moves the slides. The real one presses arrow keys; tests use a fake.
public protocol SlideController: AnyObject {
    func perform(_ action: SlideAction) -> SlideOutcome
    func showStatus() -> ShowStatus
}

/// The receiver's logic, free of networking and of the keyboard, so it can be tested directly.
///
/// It owns the session held with the relay and decides whether each incoming command runs:
/// only commands of the current session (SES-4), newer than the last one handled (CMD-3) and
/// younger than the time limit (CMD-4) are executed. A repeated command is answered from the
/// stored result and never run twice.
///
/// Not thread-safe: call every method from the main queue.
public final class ReceiverEngine {
    public struct State: Equatable {
        public var relayOnline = false
        public var pairCode: String?
        public var pairCodeExpiresAt: Date?
        public var pairNotice: String?
        public var sessionID: String?
        public var phoneName: String?
        public var phoneOnline = false
        public var show: ShowStatus = .notRunning
        public var handledCount = 0
        public var lastResult: String?

        public init() {}
    }

    public private(set) var state = State() {
        didSet { if state != oldValue { onState(state) } }
    }

    // Outputs, set by the owner.
    public var send: (Wire) -> Void = { _ in }
    public var onState: (State) -> Void = { _ in }
    public var log: (String) -> Void = { _ in }
    /// Local wall clock in milliseconds; replaceable in tests.
    public var nowMs: () -> Int64 = wallClockMs

    private let controller: SlideController
    private let macName: String
    private var secret: String?
    private var lastSeq: Int64 = 0
    private var lastAck: Wire?
    private var clock = ClockSync()
    private var pingID: Int64 = 0
    private var wantsPairCode = false
    private var lastReportedShow: ShowStatus?

    public init(controller: SlideController, macName: String) {
        self.controller = controller
        self.macName = macName
    }

    // MARK: Relay connection

    public func relayConnected() {
        state.relayOnline = true
        var hello = Wire(T.macHello)
        hello.v = R1Config.protocolVersion
        hello.name = macName
        hello.sid = state.sessionID
        hello.secret = secret
        send(hello)
    }

    public func relayDisconnected() {
        state.relayOnline = false
        state.phoneOnline = false
        state.pairCode = nil
        state.pairCodeExpiresAt = nil
    }

    // MARK: User actions

    /// Ask the relay for a new one-time code (SES-1).
    public func requestPairCode() {
        wantsPairCode = true
        state.pairNotice = nil
        if state.relayOnline { send(Wire(T.pairOpen)) }
    }

    public func cancelPairCode() {
        wantsPairCode = false
        state.pairCode = nil
        state.pairCodeExpiresAt = nil
        if state.relayOnline { send(Wire(T.pairClose)) }
    }

    /// End the session from the Mac (SES-4). Commands that arrive afterwards are rejected.
    public func endSession() {
        guard state.sessionID != nil else { return }
        if state.relayOnline { send(Wire(T.sessionEnd)) }
        clearSession()
    }

    /// Call every heartbeat interval: pings the relay and reports show status changes.
    public func heartbeat() {
        guard state.relayOnline else { return }
        pingID += 1
        var ping = Wire(T.ping)
        ping.id = pingID
        ping.at = nowMs()
        send(ping)
    }

    /// Re-reads whether key presses are allowed and tells the phone when that changed.
    public func refreshShowStatus() {
        let show = controller.showStatus()
        state.show = show
        guard let sid = state.sessionID, state.relayOnline, show != lastReportedShow else { return }
        lastReportedShow = show
        var status = Wire(T.macStatus)
        status.sid = sid
        status.show = show.rawValue
        send(status)
    }

    // MARK: Messages from the relay

    public func received(_ m: Wire) {
        switch m.t {
        case T.welcome:
            if let relayNow = m.now { clock.seed(relayNow: relayNow, local: nowMs()) }
            if wantsPairCode, state.sessionID == nil { send(Wire(T.pairOpen)) }

        case T.pong:
            if let sent = m.at, let relayNow = m.now {
                clock.sample(sentLocal: sent, relayNow: relayNow, receivedLocal: nowMs())
            }

        case T.ping:
            var pong = Wire(T.pong)
            pong.id = m.id
            send(pong)

        case T.pairCode:
            state.pairCode = m.code
            state.pairCodeExpiresAt = Date().addingTimeInterval(Double(m.ttlMs ?? R1Config.pairCodeTTLMs) / 1000)
            state.pairNotice = nil

        case T.pairClosed:
            wantsPairCode = false
            state.pairCode = nil
            state.pairCodeExpiresAt = nil
            state.pairNotice = m.reason

        case T.sessionStart:
            guard let sid = m.sid, let secret = m.secret else { return }
            self.secret = secret
            lastSeq = 0
            lastAck = nil
            lastReportedShow = nil
            wantsPairCode = false
            state.pairCode = nil
            state.pairCodeExpiresAt = nil
            state.sessionID = sid
            state.phoneName = m.name
            state.phoneOnline = true
            state.handledCount = 0
            state.lastResult = nil
            log("ev=session_start sid=\(sid)")
            refreshShowStatus()

        case T.sessionResumed:
            guard m.sid == state.sessionID else { return }
            state.phoneOnline = m.phoneOnline ?? false
            lastReportedShow = nil
            refreshShowStatus()

        case T.sessionEnded:
            guard m.sid == state.sessionID else { return }
            log("ev=session_ended sid=\(m.sid ?? "-") why=\(m.reason ?? "-")")
            clearSession()

        case T.peer:
            guard m.sid == state.sessionID else { return }
            if let online = m.phoneOnline {
                state.phoneOnline = online
                if online {
                    lastReportedShow = nil
                    refreshShowStatus()
                }
            }

        case T.cmd:
            handleCommand(m)

        case T.query:
            guard let sid = state.sessionID, m.sid == sid else { return }
            var last = Wire(T.last)
            last.sid = sid
            last.seq = lastSeq
            last.status = lastAck?.status ?? "rejected"
            last.reason = lastAck?.reason
            send(last)

        default:
            break
        }
    }

    // MARK: Commands (CMD-*)

    private func handleCommand(_ m: Wire) {
        let macAt = clock.relayNow(local: nowMs())
        var ack = Wire(T.ack)
        ack.sid = m.sid
        ack.seq = m.seq
        ack.relayAt = m.relayAt
        ack.macAt = macAt

        func reply(_ status: String, _ reason: String?, rememberAs seq: Int64?) {
            ack.status = status
            ack.reason = reason
            ack.doneAt = clock.relayNow(local: nowMs())
            if let seq {
                lastSeq = seq
                lastAck = ack
                state.handledCount += 1
                state.lastResult = reason ?? status
            }
            send(ack)
            log("ev=cmd sid=\(m.sid ?? "-") seq=\(m.seq ?? -1) action=\(m.action ?? "-") "
                + "status=\(status) reason=\(reason ?? "-") sentAt=\(m.sentAt ?? 0) "
                + "relayAt=\(m.relayAt ?? 0) macAt=\(macAt) doneAt=\(ack.doneAt ?? 0)")
        }

        // SES-4: commands of another or an ended session are refused.
        guard let sid = state.sessionID, m.sid == sid else {
            reply("rejected", Reason.sessionEnded, rememberAs: nil)
            return
        }
        // CMD-1: only `next` and `prev` exist.
        guard let seq = m.seq, seq > 0, let sentAt = m.sentAt,
              let action = m.action.flatMap(SlideAction.init(rawValue:))
        else {
            reply("rejected", Reason.badRequest, rememberAs: nil)
            return
        }
        // CMD-3: a repeated command is answered from the stored result and not run again.
        if seq == lastSeq, let stored = lastAck {
            send(stored)
            log("ev=cmd_repeat sid=\(sid) seq=\(seq)")
            return
        }
        if seq <= lastSeq {
            reply("rejected", Reason.duplicate, rememberAs: nil)
            return
        }
        // CMD-4: a late command is dropped, never run late.
        if macAt - sentAt > R1Config.commandTTLMs {
            reply("rejected", Reason.expired, rememberAs: seq)
            return
        }

        switch controller.perform(action) {
        case .executed:
            state.show = .ready
            reply("executed", nil, rememberAs: seq)
        case .rejected(let reason):
            if let show = ShowStatus(rawValue: reason) { state.show = show }
            reply("rejected", reason, rememberAs: seq)
        }
    }

    private func clearSession() {
        secret = nil
        lastSeq = 0
        lastAck = nil
        lastReportedShow = nil
        state.sessionID = nil
        state.phoneName = nil
        state.phoneOnline = false
    }
}

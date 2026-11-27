import Foundation
import R1Protocol

/// The relay's logic, free of any networking so it can be tested directly.
///
/// The relay pairs one phone with one Mac using a one-time code, then passes `next`/`prev`
/// commands one way and results the other way. It never stores commands (REL-6, CMD-5) and
/// it rebuilds every forwarded message from validated fields rather than passing raw input on.
///
/// Not thread-safe: call every method from one queue.
public final class RelayEngine {
    public typealias ConnID = Int

    public enum Role: String { case unknown, mac, phone }

    struct Conn {
        var role: Role = .unknown
        var name = ""
        var sid: String?
        var joinFailures = 0
        var connectedAt: Int64
        var lastSeenAt: Int64
    }

    struct PairCode {
        var mac: ConnID
        var expiresAt: Int64
        var failures = 0
    }

    struct Session {
        var sid: String
        var macSecret: String
        var phoneSecret: String
        var mac: ConnID?
        var phone: ConnID?
        var macName: String
        var phoneName: String
        var createdAt: Int64
    }

    // Outputs, set by the owner.
    public var send: (ConnID, Wire) -> Void = { _, _ in }
    public var close: (ConnID) -> Void = { _ in }
    /// Log lines carry only times and identifiers (REL-6).
    public var log: (String) -> Void = { _ in }

    // Replaceable in tests.
    public var now: () -> Int64 = wallClockMs
    public var makeCode: () -> String = { String(format: "%06d", Int.random(in: 0...999_999)) }
    public var makeToken: () -> String = {
        (0..<16).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
    }

    private var conns: [ConnID: Conn] = [:]
    private var pairCodes: [String: PairCode] = [:]
    private var sessions: [String: Session] = [:]
    private var lastPingAt: Int64 = 0
    private var pingCounter: Int64 = 0

    public init() {}

    public var connectionCount: Int { conns.count }
    public var sessionCount: Int { sessions.count }
    public var openCodeCount: Int { pairCodes.count }

    // MARK: Connection lifecycle

    public func connected(_ id: ConnID) {
        let t = now()
        conns[id] = Conn(connectedAt: t, lastSeenAt: t)
        log("conn=\(id) ev=open")
    }

    public func disconnected(_ id: ConnID) {
        guard let conn = conns.removeValue(forKey: id) else { return }
        removeCodes(ownedBy: id, notify: false, reason: "")
        if let sid = conn.sid, var session = sessions[sid] {
            if session.mac == id {
                session.mac = nil
                sessions[sid] = session
                if let phone = session.phone { sendPeer(phone, sid: sid, macOnline: false) }
            } else if session.phone == id {
                session.phone = nil
                sessions[sid] = session
                if let mac = session.mac { sendPeer(mac, sid: sid, phoneOnline: false) }
            }
        }
        log("conn=\(id) role=\(conn.role.rawValue) ev=close sid=\(conn.sid ?? "-")")
    }

    public func received(_ id: ConnID, text: String) {
        guard conns[id] != nil else { return }
        guard text.utf8.count <= R1Config.maxMessageBytes, let m = Wire.parse(text) else {
            var e = Wire(T.error)
            e.reason = Reason.badRequest
            send(id, e)
            return
        }
        conns[id]?.lastSeenAt = now()

        switch m.t {
        case T.macHello: hello(id, m, role: .mac)
        case T.phoneHello: hello(id, m, role: .phone)
        case T.ping:
            var r = Wire(T.pong)
            r.id = m.id
            r.at = m.at
            r.now = now()
            send(id, r)
        case T.pong: break
        case T.pairOpen: pairOpen(id)
        case T.pairClose: removeCodes(ownedBy: id, notify: false, reason: "")
        case T.pairJoin: pairJoin(id, m)
        case T.cmd: command(id, m)
        case T.query: query(id, m)
        case T.ack, T.last, T.macStatus: fromMac(id, m)
        case T.sessionEnd: sessionEnd(id)
        default: break // unknown message types are ignored
        }
    }

    /// Call about once a second: expires codes and sessions, drops silent connections and
    /// sends the relay-side heartbeat (CMD-7).
    public func tick() {
        let t = now()

        for (code, pc) in pairCodes where pc.expiresAt <= t {
            pairCodes[code] = nil
            notifyCodeClosed(pc.mac, reason: "expired")
        }

        for (sid, s) in sessions where t - s.createdAt > R1Config.sessionMaxAgeMs {
            endSession(sid, reasonFor: { _ in "expired" })
        }

        let silenceLimit = R1Config.heartbeatIntervalMs * (R1Config.heartbeatMissLimit + 1)
        for (id, c) in conns {
            if c.role == .unknown, t - c.connectedAt > R1Config.helloTimeoutMs {
                log("conn=\(id) ev=drop why=no_hello")
                close(id)
            } else if t - c.lastSeenAt > silenceLimit {
                log("conn=\(id) ev=drop why=silent")
                close(id)
            }
        }

        if t - lastPingAt >= R1Config.heartbeatIntervalMs {
            lastPingAt = t
            pingCounter += 1
            for (id, c) in conns where c.role != .unknown {
                var p = Wire(T.ping)
                p.id = pingCounter
                p.now = t
                send(id, p)
            }
        }
    }

    // MARK: Hello and resume

    private func hello(_ id: ConnID, _ m: Wire, role: Role) {
        guard var conn = conns[id], conn.role == .unknown else { return } // role is set once
        conn.role = role
        conn.name = String((m.name ?? "").prefix(64))
        conns[id] = conn

        var w = Wire(T.welcome)
        w.v = R1Config.protocolVersion
        w.now = now()
        send(id, w)
        log("conn=\(id) role=\(role.rawValue) ev=hello")

        if let sid = m.sid, let secret = m.secret {
            resume(id, role: role, sid: sid, secret: secret)
        }
    }

    private func resume(_ id: ConnID, role: Role, sid: String, secret: String) {
        guard var session = sessions[sid],
              now() - session.createdAt <= R1Config.sessionMaxAgeMs,
              constantTimeEqual(secret, role == .mac ? session.macSecret : session.phoneSecret)
        else {
            var e = Wire(T.sessionEnded)
            e.sid = sid
            e.reason = "unknown"
            send(id, e)
            return
        }

        // A newer connection in the same role replaces the older one.
        let previous = role == .mac ? session.mac : session.phone
        if let previous, previous != id {
            conns[previous]?.sid = nil
            close(previous)
        }
        if role == .mac { session.mac = id } else { session.phone = id }
        sessions[sid] = session
        conns[id]?.sid = sid

        var r = Wire(T.sessionResumed)
        r.sid = sid
        if role == .mac {
            r.name = session.phoneName
            r.phoneOnline = session.phone != nil
            send(id, r)
            if let phone = session.phone { sendPeer(phone, sid: sid, macOnline: true) }
        } else {
            r.macName = session.macName
            r.macOnline = session.mac != nil
            send(id, r)
            if let mac = session.mac { sendPeer(mac, sid: sid, phoneOnline: true) }
        }
        log("conn=\(id) role=\(role.rawValue) ev=resume sid=\(sid)")
    }

    // MARK: Pairing (SES-1, SES-2)

    private func pairOpen(_ id: ConnID) {
        guard let conn = conns[id], conn.role == .mac else { return }
        removeCodes(ownedBy: id, notify: false, reason: "")

        var code = makeCode()
        var tries = 0
        while pairCodes[code] != nil, tries < 50 {
            code = makeCode()
            tries += 1
        }
        guard pairCodes[code] == nil else { return }

        pairCodes[code] = PairCode(mac: id, expiresAt: now() + R1Config.pairCodeTTLMs)
        var w = Wire(T.pairCode)
        w.code = code
        w.ttlMs = R1Config.pairCodeTTLMs
        send(id, w)
        log("conn=\(id) ev=pair_open")
    }

    private func pairJoin(_ id: ConnID, _ m: Wire) {
        guard let conn = conns[id], conn.role == .phone else { return }

        func fail(_ reason: String, left: Int) {
            var f = Wire(T.pairFail)
            f.reason = reason
            f.left = left
            send(id, f)
        }

        if conn.joinFailures >= R1Config.pairCodeMaxFailures {
            fail("locked", left: 0)
            return
        }

        let code = m.code ?? ""
        guard let pc = pairCodes[code], pc.expiresAt > now(), let macConn = conns[pc.mac] else {
            let failures = conn.joinFailures + 1
            conns[id]?.joinFailures = failures
            // A wrong guess cannot be tied to one code, so it counts against every open code.
            for (key, var open) in pairCodes {
                open.failures += 1
                if open.failures >= R1Config.pairCodeMaxFailures {
                    pairCodes[key] = nil
                    notifyCodeClosed(open.mac, reason: "locked")
                } else {
                    pairCodes[key] = open
                }
            }
            fail("bad_code", left: max(0, R1Config.pairCodeMaxFailures - failures))
            log("conn=\(id) ev=pair_fail")
            return
        }

        pairCodes[code] = nil // single use

        // SES-2: a new pairing ends the earlier session on either side.
        if let old = macConn.sid { endSession(old, reasonFor: { $0 == pc.mac ? nil : "replaced" }) }
        if let old = conn.sid { endSession(old, reasonFor: { $0 == id ? nil : "replaced" }) }

        let sid = String(makeToken().prefix(16))
        let session = Session(
            sid: sid,
            macSecret: makeToken(),
            phoneSecret: makeToken(),
            mac: pc.mac,
            phone: id,
            macName: macConn.name,
            phoneName: String((m.name ?? "").prefix(64)),
            createdAt: now()
        )
        sessions[sid] = session
        conns[id]?.sid = sid
        conns[id]?.joinFailures = 0
        conns[pc.mac]?.sid = sid

        var ok = Wire(T.pairOK)
        ok.sid = sid
        ok.secret = session.phoneSecret
        ok.macName = session.macName
        ok.macOnline = true
        send(id, ok)

        var start = Wire(T.sessionStart)
        start.sid = sid
        start.secret = session.macSecret
        start.name = session.phoneName
        send(pc.mac, start)
        log("ev=pair_ok sid=\(sid) mac=\(pc.mac) phone=\(id)")
    }

    private func removeCodes(ownedBy mac: ConnID, notify: Bool, reason: String) {
        for (code, pc) in pairCodes where pc.mac == mac {
            pairCodes[code] = nil
            if notify { notifyCodeClosed(mac, reason: reason) }
        }
    }

    private func notifyCodeClosed(_ mac: ConnID, reason: String) {
        guard conns[mac] != nil else { return }
        var w = Wire(T.pairClosed)
        w.reason = reason
        send(mac, w)
    }

    // MARK: Commands and results (CMD-*)

    private func command(_ id: ConnID, _ m: Wire) {
        guard let conn = conns[id], conn.role == .phone else { return }
        let t = now()

        func reject(_ reason: String) {
            var a = Wire(T.ack)
            a.sid = m.sid
            a.seq = m.seq
            a.status = "rejected"
            a.reason = reason
            a.relayAt = t
            send(id, a)
            log("ev=cmd_reject sid=\(m.sid ?? "-") seq=\(m.seq ?? -1) why=\(reason)")
        }

        guard let sid = m.sid, conn.sid == sid, let session = sessions[sid],
              t - session.createdAt <= R1Config.sessionMaxAgeMs
        else {
            reject(Reason.sessionEnded)
            return
        }
        // CMD-1: only `next` and `prev` exist.
        guard let action = m.action, action == "next" || action == "prev",
              let seq = m.seq, seq > 0, let sentAt = m.sentAt
        else {
            reject(Reason.badRequest)
            return
        }
        // CMD-4: late commands are dropped, never run late.
        if t - sentAt > R1Config.commandTTLMs {
            reject(Reason.expired)
            return
        }
        // CMD-5: nothing is queued for an absent Mac.
        guard let mac = session.mac else {
            reject(Reason.macOffline)
            return
        }

        var f = Wire(T.cmd)
        f.sid = sid
        f.seq = seq
        f.action = action
        f.sentAt = sentAt
        f.relayAt = t
        send(mac, f)
        log("ev=cmd sid=\(sid) seq=\(seq) relayAt=\(t)")
    }

    private func query(_ id: ConnID, _ m: Wire) {
        guard let conn = conns[id], conn.role == .phone, let sid = conn.sid, m.sid == sid,
              let session = sessions[sid]
        else { return }
        guard let mac = session.mac else {
            sendPeer(id, sid: sid, macOnline: false)
            return
        }
        var q = Wire(T.query)
        q.sid = sid
        send(mac, q)
    }

    private func fromMac(_ id: ConnID, _ m: Wire) {
        guard let conn = conns[id], conn.role == .mac, let sid = conn.sid, m.sid == sid,
              let session = sessions[sid], let phone = session.phone
        else { return }

        var f = Wire(m.t)
        f.sid = sid
        if m.t == T.macStatus {
            f.show = m.show.map { String($0.prefix(32)) }
        } else {
            f.seq = m.seq
            f.status = m.status == "executed" ? "executed" : "rejected"
            f.reason = m.reason.map { String($0.prefix(32)) }
            f.relayAt = m.relayAt
            f.macAt = m.macAt
            f.doneAt = m.doneAt
            if m.t == T.ack {
                log("ev=ack sid=\(sid) seq=\(m.seq ?? -1) status=\(f.status ?? "-") at=\(now())")
            }
        }
        send(phone, f)
    }

    // MARK: Ending a session (SES-4)

    private func sessionEnd(_ id: ConnID) {
        guard let sid = conns[id]?.sid else { return }
        endSession(sid, reasonFor: { $0 == id ? "local" : "peer" })
    }

    /// Removes a session and tells each connected side why. Returning nil skips that side.
    private func endSession(_ sid: String, reasonFor: (ConnID) -> String?) {
        guard let session = sessions.removeValue(forKey: sid) else { return }
        for member in [session.mac, session.phone].compactMap({ $0 }) {
            if conns[member]?.sid == sid { conns[member]?.sid = nil }
            guard let reason = reasonFor(member) else { continue }
            var e = Wire(T.sessionEnded)
            e.sid = sid
            e.reason = reason
            send(member, e)
        }
        log("ev=session_end sid=\(sid)")
    }

    // MARK: Helpers

    private func sendPeer(_ to: ConnID, sid: String, macOnline: Bool? = nil, phoneOnline: Bool? = nil) {
        var p = Wire(T.peer)
        p.sid = sid
        p.macOnline = macOnline
        p.phoneOnline = phoneOnline
        send(to, p)
    }

    private func constantTimeEqual(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        guard x.count == y.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<x.count { diff |= x[i] ^ y[i] }
        return diff == 0
    }
}

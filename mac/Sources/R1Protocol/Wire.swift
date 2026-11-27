import Foundation

/// Tunable values shared by the relay, the Mac receiver and (mirrored in TypeScript) the Even Hub app.
/// All of these are [제안] values in the PRD and may be adjusted after latency measurements.
public enum R1Config {
    public static let protocolVersion = 1
    /// CMD-4: a command older than this is not executed.
    public static let commandTTLMs: Int64 = 1_000
    /// SES-1: one-time code lifetime.
    public static let pairCodeTTLMs: Int64 = 120_000
    /// SES-1: wrong attempts before a code is discarded.
    public static let pairCodeMaxFailures = 5
    /// SES-4: maximum session lifetime.
    public static let sessionMaxAgeMs: Int64 = 12 * 60 * 60 * 1_000
    /// CMD-7: heartbeat interval and the number of misses that count as a lost connection.
    public static let heartbeatIntervalMs: Int64 = 5_000
    public static let heartbeatMissLimit: Int64 = 2
    /// A connection that has not introduced itself within this time is closed.
    public static let helloTimeoutMs: Int64 = 10_000
    public static let maxMessageBytes = 4_096
}

/// Message type names (`t` field).
public enum T {
    public static let macHello = "mac.hello"
    public static let phoneHello = "phone.hello"
    public static let welcome = "welcome"
    public static let ping = "ping"
    public static let pong = "pong"
    public static let pairOpen = "pair.open"
    public static let pairClose = "pair.close"
    public static let pairCode = "pair.code"
    public static let pairClosed = "pair.closed"
    public static let pairJoin = "pair.join"
    public static let pairOK = "pair.ok"
    public static let pairFail = "pair.fail"
    public static let sessionStart = "session.start"
    public static let sessionResumed = "session.resumed"
    public static let sessionEnd = "session.end"
    public static let sessionEnded = "session.ended"
    public static let peer = "peer"
    public static let cmd = "cmd"
    public static let ack = "ack"
    public static let query = "query"
    public static let last = "last"
    public static let macStatus = "mac.status"
    public static let error = "error"
}

/// Reasons a command is rejected (PRD CMD-2).
public enum Reason {
    public static let noShow = "no_show"
    public static let ambiguous = "ambiguous"
    public static let permission = "permission"
    public static let expired = "expired"
    public static let duplicate = "duplicate"
    public static let sessionEnded = "session_ended"
    public static let macOffline = "mac_offline"
    public static let badRequest = "bad_request"
    public static let error = "error"
}

/// One JSON message. Every message is a flat object; unused fields are omitted.
/// All times are milliseconds on the relay's clock (each side converts with `ClockSync`).
public struct Wire: Codable, Equatable {
    public var t: String
    public var v: Int?
    public var name: String?
    public var code: String?
    public var ttlMs: Int64?
    public var sid: String?
    public var secret: String?
    public var seq: Int64?
    public var action: String?
    public var sentAt: Int64?
    public var relayAt: Int64?
    public var macAt: Int64?
    public var doneAt: Int64?
    public var status: String?
    public var reason: String?
    public var id: Int64?
    public var at: Int64?
    public var now: Int64?
    public var macName: String?
    public var macOnline: Bool?
    public var phoneOnline: Bool?
    public var show: String?
    public var left: Int?

    public init(_ t: String) { self.t = t }

    public func json() -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(self), let text = String(data: data, encoding: .utf8) else {
            return "{\"t\":\"error\"}"
        }
        return text
    }

    public static func parse(_ text: String) -> Wire? {
        guard let data = text.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(Wire.self, from: data)
    }
}

/// Estimates the difference between the local clock and the relay's clock, so that command age
/// (CMD-4) can be judged without assuming the phone and the Mac have matching clocks.
public struct ClockSync {
    private var samples: [(rtt: Int64, offset: Int64)] = []
    private var seedOffset: Int64 = 0

    public init() {}

    /// Rough first estimate from the relay's `welcome` message.
    public mutating func seed(relayNow: Int64, local: Int64) {
        seedOffset = relayNow - local
    }

    /// Refined estimate from a ping/pong round trip.
    public mutating func sample(sentLocal: Int64, relayNow: Int64, receivedLocal: Int64) {
        let rtt = max(0, receivedLocal - sentLocal)
        samples.append((rtt, relayNow - (sentLocal + rtt / 2)))
        if samples.count > 8 { samples.removeFirst() }
    }

    /// Offset from the round trip with the least delay among the recent samples.
    public var offset: Int64 {
        samples.min(by: { $0.rtt < $1.rtt })?.offset ?? seedOffset
    }

    public func relayNow(local: Int64) -> Int64 { local + offset }
}

public func wallClockMs() -> Int64 {
    Int64((Date().timeIntervalSince1970 * 1000).rounded())
}

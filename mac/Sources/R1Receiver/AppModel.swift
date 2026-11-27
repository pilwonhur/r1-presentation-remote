import AppKit
import Foundation
import R1Protocol
import R1ReceiverCore

/// Appends timing lines to ~/Library/Logs/R1Receiver/receiver.log for the latency analysis
/// in the acceptance test (PRD §8.2). Lines hold times and identifiers only.
final class FileLogger {
    let directory: URL
    private var handle: FileHandle?
    private let formatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    init() {
        directory = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Logs/R1Receiver", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("receiver.log")
        if !FileManager.default.fileExists(atPath: file.path) {
            FileManager.default.createFile(atPath: file.path, contents: nil)
        }
        handle = try? FileHandle(forWritingTo: file)
        _ = try? handle?.seekToEnd()
    }

    func write(_ line: String) {
        guard let data = "\(formatter.string(from: Date())) \(line)\n".data(using: .utf8) else { return }
        try? handle?.write(contentsOf: data)
    }
}

/// Everything the menu shows and every action it can take. Lives on the main thread.
final class AppModel: ObservableObject {
    @Published var state = ReceiverEngine.State()
    @Published var relayOrigin: String
    @Published var originProblem: String?
    @Published var keyboardAllowed = false
    @Published var secondsLeft = 0

    private let controller = KeyboardController()
    private let connection = RelayConnection()
    private let engine: ReceiverEngine
    private let logger = FileLogger()
    private var timer: Timer?
    private var ticks = 0
    private var activity: NSObjectProtocol?

    private static let originKey = "relayOrigin"

    init() {
        let macName = Host.current().localizedName ?? "Mac"
        engine = ReceiverEngine(controller: controller, macName: macName)
        relayOrigin = UserDefaults.standard.string(forKey: Self.originKey) ?? Self.bundledOrigin() ?? ""

        engine.send = { [weak self] wire in self?.connection.send(wire) }
        engine.log = { [weak self] line in self?.logger.write(line) }
        engine.onState = { [weak self] newState in
            guard let self else { return }
            self.state = newState
            self.updateSessionActivity()
        }
        connection.onOpen = { [weak self] in
            self?.logger.write("ev=relay_open")
            self?.engine.relayConnected()
        }
        connection.onClose = { [weak self] in
            self?.logger.write("ev=relay_close")
            self?.engine.relayDisconnected()
        }
        connection.onMessage = { [weak self] wire in self?.engine.received(wire) }

        logger.write("ev=launch mac=\(macName)")
        connect()
        refreshPermission()

        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// ADDR-3: the default relay address comes from the settings file bundled at build time
    /// (config/relay.json), never from source code.
    private static func bundledOrigin() -> String? {
        if let fromEnvironment = ProcessInfo.processInfo.environment["R1_RELAY_ORIGIN"] {
            return fromEnvironment
        }
        guard let url = Bundle.main.url(forResource: "relay", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        return (object["url"] ?? object["origin"]) as? String
    }

    // MARK: Actions

    func applyOrigin() {
        UserDefaults.standard.set(relayOrigin, forKey: Self.originKey)
        connect()
    }

    private func connect() {
        guard let url = relayWebSocketURL(origin: relayOrigin) else {
            originProblem = relayOrigin.isEmpty ? "중계 서버 주소를 입력하세요" : "주소 형식이 올바르지 않습니다 (https://…)"
            connection.stop()
            return
        }
        originProblem = nil
        connection.start(url: url)
    }

    func requestPairCode() { engine.requestPairCode() }
    func cancelPairCode() { engine.cancelPairCode() }
    func endSession() { engine.endSession() }

    /// Opens macOS's Accessibility permission flow. Only ever triggered by a click in the menu,
    /// never while presenting (MAC-8).
    func askPermission() {
        KeyboardController.requestPermission()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    func openLogFolder() {
        NSWorkspace.shared.open(logger.directory)
    }

    func quit() {
        engine.endSession() // SES-4: quitting the receiver ends the session
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            NSApplication.shared.terminate(nil)
        }
    }

    // MARK: Periodic work

    private func tick() {
        ticks += 1
        if let expires = state.pairCodeExpiresAt {
            secondsLeft = max(0, Int(expires.timeIntervalSinceNow.rounded()))
        } else {
            secondsLeft = 0
        }
        if ticks % 2 == 0 {
            refreshPermission()
            engine.refreshShowStatus()
        }
        if ticks % Int(R1Config.heartbeatIntervalMs / 1000) == 0 {
            engine.heartbeat()
            // CMD-7: two missed heartbeats (plus slack) mean the link is gone.
            let limit = Double(R1Config.heartbeatIntervalMs * R1Config.heartbeatMissLimit) / 1000 + 2
            connection.dropIfSilent(longerThan: limit)
        }
    }

    private func refreshPermission() {
        keyboardAllowed = controller.showStatus() == .ready
    }

    /// MAC-7: keep macOS from napping the app while a session is live.
    private func updateSessionActivity() {
        if state.sessionID != nil, activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical],
                reason: "R1 presentation session"
            )
        } else if state.sessionID == nil, let current = activity {
            ProcessInfo.processInfo.endActivity(current)
            activity = nil
        }
    }

    // MARK: Text for the menu

    var relayText: String {
        if originProblem != nil { return "중계 서버 주소 필요" }
        return state.relayOnline ? "중계 서버 연결됨" : "중계 서버 연결 끊김"
    }

    var keyboardText: String {
        keyboardAllowed ? "키 입력 준비됨 (→ 다음 · ← 이전)" : "손쉬운 사용 권한 필요"
    }

    var needsPermissionButton: Bool { !keyboardAllowed }

    var iconName: String {
        if state.sessionID != nil { return state.phoneOnline ? "dot.radiowaves.left.and.right" : "wifi.exclamationmark" }
        return state.relayOnline ? "rectangle.on.rectangle" : "rectangle.on.rectangle.slash"
    }
}

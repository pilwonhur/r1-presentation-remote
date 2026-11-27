import AppKit
import SwiftUI
import R1ReceiverCore

/// Menu-bar app for the presenting Mac (PRD §4.3).
///
/// It has no Dock icon and no window of its own, and it never shows an alert or a
/// notification, so it cannot take focus away from a running slide show (MAC-8). Its panel
/// opens only when the menu-bar icon is clicked.
@main
struct R1ReceiverApp: App {
    @StateObject private var model = AppModel()

    init() {
        NSApplication.shared.setActivationPolicy(.accessory)
    }

    var body: some Scene {
        MenuBarExtra {
            MenuPanel(model: model)
        } label: {
            Image(systemName: model.iconName)
        }
        .menuBarExtraStyle(.window)
    }
}

struct MenuPanel: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("R1 발표 수신기").font(.headline)
                Spacer()
                Circle()
                    .fill(model.state.relayOnline ? Color.green : Color.orange)
                    .frame(width: 8, height: 8)
                Text(model.relayText).font(.caption).foregroundStyle(.secondary)
            }

            Divider()
            if model.state.sessionID != nil {
                sessionSection
            } else {
                pairingSection
            }

            Divider()
            keyboardSection

            Divider()
            settingsSection
        }
        .padding(14)
        .frame(width: 340)
    }

    // MARK: Pairing (SES-1)

    @ViewBuilder private var pairingSection: some View {
        if let code = model.state.pairCode {
            VStack(alignment: .leading, spacing: 6) {
                Text("iPhone의 발표 앱에 이 코드를 입력하세요").font(.caption).foregroundStyle(.secondary)
                Text(spaced(code))
                    .font(.system(size: 34, weight: .semibold, design: .monospaced))
                    .textSelection(.enabled)
                HStack {
                    Text("남은 시간 \(model.secondsLeft)초").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("새 코드") { model.requestPairCode() }
                    Button("취소") { model.cancelPairCode() }
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 6) {
                if let notice = model.state.pairNotice {
                    Text(notice == "locked" ? "잘못된 코드가 여러 번 입력되어 코드를 폐기했습니다" : "코드가 만료되었습니다")
                        .font(.caption).foregroundStyle(.orange)
                }
                Button("연결 코드 받기") { model.requestPairCode() }
                    .disabled(!model.state.relayOnline)
                if !model.state.relayOnline {
                    Text("중계 서버에 연결되면 코드를 받을 수 있습니다. Tailscale이 켜져 있는지 확인하세요.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    // MARK: Session (MAC-7)

    private var sessionSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("연결된 기기").foregroundStyle(.secondary)
                Text(model.state.phoneName?.isEmpty == false ? model.state.phoneName! : "iPhone")
                Spacer()
                Text(model.state.phoneOnline ? "온라인" : "오프라인")
                    .font(.caption)
                    .foregroundStyle(model.state.phoneOnline ? Color.green : Color.orange)
            }
            HStack {
                Text("처리한 명령 \(model.state.handledCount)개").font(.caption).foregroundStyle(.secondary)
                if let last = model.state.lastResult {
                    Text("· 마지막: \(last)").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("세션 종료") { model.endSession() }
            }
        }
    }

    // MARK: Key presses (MAC-1, MAC-4)

    private var keyboardSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("키 입력").foregroundStyle(.secondary)
                Text(model.keyboardText)
                Spacer()
            }
            Text("링 입력은 맨 앞에 있는 앱에 화살표 키로 전달됩니다. 발표 프로그램을 맨 앞에 두세요.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if model.needsPermissionButton {
                Text("시스템 설정 → 개인정보 보호 및 보안 → 손쉬운 사용에서 R1 Receiver를 켜야 합니다. 앱을 다시 빌드했다면 목록에서 지우고 다시 추가하세요.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("권한 설정 열기") { model.askPermission() }
            }
        }
    }

    // MARK: Settings (ADDR-3)

    private var settingsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("중계 서버 주소").font(.caption).foregroundStyle(.secondary)
            HStack {
                TextField("https://…", text: $model.relayOrigin)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { model.applyOrigin() }
                Button("적용") { model.applyOrigin() }
            }
            if let problem = model.originProblem {
                Text(problem).font(.caption).foregroundStyle(.orange)
            }
            HStack {
                Button("로그 폴더 열기") { model.openLogFolder() }
                Spacer()
                Button("종료") { model.quit() }
            }
        }
    }

    private func spaced(_ code: String) -> String {
        guard code.count == 6 else { return code }
        return code.prefix(3) + " " + code.suffix(3)
    }
}

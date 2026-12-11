import AppKit
import Observation
import SwiftUI
import VaultAudit

enum AlertSettings {
    static let sirenKey = "dangerSiren"
    static let repeatKey = "dangerRepeatUntilAcknowledged"
    static let windowKey = "dangerWindow"
    static let snoozedUntilKey = "dangerSnoozedUntil"
    static let sirenFileName = "VaultSiren.wav"
}

/// The siren: a tone sweeping between 650 and 1450 Hz, generated for Vault (no borrowed
/// sound) and shipped in the app bundle, where notifications find it by name.
enum SirenSound {
    static var url: URL? { Bundle.main.url(forResource: "VaultSiren", withExtension: "wav") }
}

/// While Vault runs, a danger alert opens a red window on top of everything and the siren
/// plays (in a loop, until acknowledged, at most 3 minutes).
@MainActor
@Observable
final class DangerAlertCenter {
    struct Active: Identifiable, Hashable {
        let id = UUID()
        let title: String
        let body: String
        let date: Date
    }

    private(set) var active: [Active] = []
    @ObservationIgnored private var panel: NSPanel?
    @ObservationIgnored private var sound: NSSound?
    @ObservationIgnored private var stopTask: Task<Void, Never>?
    @ObservationIgnored var openMonitoring: (() -> Void)?

    static let shared = DangerAlertCenter()

    var isSnoozed: Bool {
        let until = UserDefaults.standard.double(forKey: AlertSettings.snoozedUntilKey)
        return until > Date().timeIntervalSince1970
    }

    var snoozedUntil: Date? {
        isSnoozed ? Date(timeIntervalSince1970: UserDefaults.standard.double(forKey: AlertSettings.snoozedUntilKey)) : nil
    }

    func raise(title: String, body: String) {
        active.insert(Active(title: title, body: body, date: Date()), at: 0)
        active = Array(active.prefix(20))
        if UserDefaults.standard.object(forKey: AlertSettings.windowKey) as? Bool ?? true { showPanel() }
        NSApp.requestUserAttention(.criticalRequest)
        if !isSnoozed, UserDefaults.standard.object(forKey: AlertSettings.sirenKey) as? Bool ?? true { playSiren() }
    }

    func acknowledge() {
        stopSiren()
        active = []
        panel?.orderOut(nil)
    }

    func snooze(hours: Double = 1) {
        UserDefaults.standard.set(Date().addingTimeInterval(hours * 3600).timeIntervalSince1970, forKey: AlertSettings.snoozedUntilKey)
        acknowledge()
    }

    func unsnooze() { UserDefaults.standard.removeObject(forKey: AlertSettings.snoozedUntilKey) }

    func playSiren() {
        stopTask?.cancel()
        sound?.stop()
        guard let url = SirenSound.url, let sound = NSSound(contentsOf: url, byReference: true) else { return }
        sound.loops = UserDefaults.standard.object(forKey: AlertSettings.repeatKey) as? Bool ?? true
        sound.play()
        self.sound = sound
        stopTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(180))
            self?.stopSiren()
        }
    }

    func stopSiren() {
        stopTask?.cancel()
        stopTask = nil
        sound?.stop()
        sound = nil
    }

    private func showPanel() {
        if panel == nil {
            let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 440, height: 260),
                                styleMask: [.titled, .fullSizeContentView, .hudWindow, .utilityWindow],   // no close box: Acknowledge stops the siren
                                backing: .buffered, defer: false)
            panel.title = "Danger"
            panel.titlebarAppearsTransparent = true
            panel.level = .statusBar
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.isReleasedWhenClosed = false
            panel.hidesOnDeactivate = false
            panel.contentView = NSHostingView(rootView: DangerAlertView(center: self))
            self.panel = panel
        }
        guard let panel else { return }
        if !panel.isVisible { panel.center() }
        panel.orderFrontRegardless()
    }
}

private struct DangerAlertView: View {
    let center: DangerAlertCenter

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.octagon.fill")
                    .font(.system(size: 30))
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, .red)
                    .symbolEffect(.pulse, options: .repeating)
                VStack(alignment: .leading, spacing: 2) {
                    Text("DANGER").font(.system(size: 18, weight: .heavy)).foregroundStyle(.red)
                    Text(center.active.count == 1 ? "1 problem needs you now" : "\(center.active.count) problems need you now")
                        .foregroundStyle(.secondary)
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(center.active) { alert in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text(alert.title).font(.headline)
                                Spacer()
                                Text(alert.date.formatted(date: .omitted, time: .shortened)).font(.caption).foregroundStyle(.secondary)
                            }
                            Text(alert.body).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(8)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.red.opacity(0.12)))
                    }
                }
            }
            .frame(maxHeight: 220)
            HStack {
                Button("Mute for 1 Hour") { center.snooze() }
                Spacer()
                Button("Open Monitoring") {
                    center.stopSiren()
                    center.openMonitoring?()
                }
                Button("Acknowledge") { center.acknowledge() }
                    .keyboardShortcut(.defaultAction)
                    .tint(.red)
            }
        }
        .padding(18)
        .frame(width: 440)
    }
}

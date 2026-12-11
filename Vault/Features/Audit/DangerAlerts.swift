import AppKit
import Observation
import SwiftUI
import VaultAudit
import VaultModels

enum AlertSettings {
    static let sirenKey = "dangerSiren"
    static let repeatKey = "dangerRepeatUntilAcknowledged"
    static let windowKey = "dangerWindow"
    static let snoozedUntilKey = "dangerSnoozedUntil"
    static let sirenFileName = "VaultSiren.wav"
}

/// A siren drawn in code (no borrowed sound): a tone sweeping up and down, written once
/// as a WAV into the app's Library/Sounds, where notifications can use it by name.
enum SirenSound {
    static var url: URL {
        let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
        return library.appendingPathComponent("Sounds", isDirectory: true).appendingPathComponent(AlertSettings.sirenFileName)
    }

    /// Writes the file if it isn't there yet.
    static func install() {
        guard !FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try wav(seconds: 6).write(to: url, options: .atomic)
        } catch {
            Log.vault.error("Siren sound not written: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// 16-bit mono PCM: a wail between 650 and 1450 Hz, one cycle per 1.2 s.
    static func wav(seconds: Double, rate: Int = 22_050) -> Data {
        let count = Int(seconds * Double(rate))
        var samples = [Int16](repeating: 0, count: count)
        var phase = 0.0
        for index in 0..<count {
            let t = Double(index) / Double(rate)
            let sweep = 0.5 - 0.5 * cos(2 * .pi * t / 1.2)
            let frequency = 650 + 800 * sweep
            phase += 2 * .pi * frequency / Double(rate)
            // A little third harmonic makes it cut through like a real siren.
            let value = 0.8 * sin(phase) + 0.2 * sin(3 * phase)
            let fade = min(1, t / 0.05, (seconds - t) / 0.05)
            samples[index] = Int16(max(-1, min(1, value * fade)) * 0.85 * Double(Int16.max))
        }
        var data = Data()
        func append<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        let bytes = count * 2
        data.append(contentsOf: Array("RIFF".utf8)); append(UInt32(36 + bytes))
        data.append(contentsOf: Array("WAVE".utf8))
        data.append(contentsOf: Array("fmt ".utf8)); append(UInt32(16)); append(UInt16(1)); append(UInt16(1))
        append(UInt32(rate)); append(UInt32(rate * 2)); append(UInt16(2)); append(UInt16(16))
        data.append(contentsOf: Array("data".utf8)); append(UInt32(bytes))
        samples.forEach { append($0) }
        return data
    }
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
        SirenSound.install()
        stopTask?.cancel()
        sound?.stop()
        guard let sound = NSSound(contentsOf: SirenSound.url, byReference: true) else { return }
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
                                styleMask: [.titled, .closable, .fullSizeContentView, .hudWindow, .utilityWindow],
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

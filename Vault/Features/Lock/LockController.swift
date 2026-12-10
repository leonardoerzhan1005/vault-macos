import AppKit
import CoreGraphics
import Observation
import VaultModels
import VaultSecurity

enum LockReason: String {
    case manual, idle, sleep, screenLock
}

enum LockSettings {
    static let autoLockMinutesKey = "autoLockMinutes"
    static let lockOnSleepKey = "lockOnSleep"
    static let lockOnScreenLockKey = "lockOnScreenLock"

    static func register() {
        UserDefaults.standard.register(defaults: [
            autoLockMinutesKey: 10,
            lockOnSleepKey: true,
            lockOnScreenLockKey: true,
        ])
    }
}

/// Vault lock state. Unlock = Touch ID / Mac password; auto-lock on idle, sleep and screen lock.
@MainActor
@Observable
final class LockController {
    private(set) var isLocked = true
    private(set) var isUnlocking = false
    private(set) var lastError: String?

    /// The Touch ID prompt is shown automatically only once, at launch.
    @ObservationIgnored private var didAutoPrompt = false
    @ObservationIgnored private let gate: BiometricGate
    @ObservationIgnored private var idleTask: Task<Void, Never>?
    @ObservationIgnored private var observers: [(NotificationCenter, NSObjectProtocol)] = []

    init(gate: BiometricGate) {
        self.gate = gate
        LockSettings.register()
    }

    func unlock() async {
        guard isLocked, !isUnlocking else { return }
        isUnlocking = true
        lastError = nil
        defer { isUnlocking = false }
        do {
            _ = try await gate.authenticate(reason: "unlock your connections")
            isLocked = false
            Log.vault.info("Vault unlocked")
        } catch VaultError.authenticationCancelled {
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    func unlockAtLaunch() async {
        guard !didAutoPrompt else { return }
        didAutoPrompt = true
        await unlock()
    }

    func lock(reason: LockReason) {
        guard !isLocked else { return }
        gate.invalidate()
        isLocked = true
        Log.vault.info("Vault locked: \(reason.rawValue, privacy: .public)")
    }

    func startMonitoring() {
        guard observers.isEmpty else { return }
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification] {
            let token = workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    if UserDefaults.standard.bool(forKey: LockSettings.lockOnSleepKey) { self?.lock(reason: .sleep) }
                }
            }
            observers.append((workspace, token))
        }
        let distributed = DistributedNotificationCenter.default()
        let token = distributed.addObserver(
            forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                if UserDefaults.standard.bool(forKey: LockSettings.lockOnScreenLockKey) {
                    self?.lock(reason: .screenLock)
                }
            }
        }
        observers.append((distributed, token))

        idleTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(20))
                self?.checkIdle()
            }
        }
    }

    private func checkIdle() {
        let minutes = UserDefaults.standard.integer(forKey: LockSettings.autoLockMinutesKey)
        guard !isLocked, minutes > 0, let anyInput = CGEventType(rawValue: ~0) else { return }
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput)
        if idle >= Double(minutes * 60) { lock(reason: .idle) }
    }
}

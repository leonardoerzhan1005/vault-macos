import SwiftUI

struct LockView: View {
    @Environment(LockController.self) private var lock

    var body: some View {
        VStack(spacing: 22) {
            HeroRing(progress: lock.isUnlocking ? 0.75 : 1, diameter: 150, lineWidth: 12) {
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 52, weight: .semibold))
                    .foregroundStyle(Theme.accentGradient)
                    .accessibilityHidden(true)
            }
            .animation(.easeInOut(duration: 0.4), value: lock.isUnlocking)
            VStack(spacing: 6) {
                Text("Vault is locked")
                    .font(.system(size: 26, weight: .bold, design: .rounded))
                Text("Unlock with Touch ID or your Mac password.")
                    .foregroundStyle(.secondary)
            }
            Button {
                Task { await lock.unlock() }
            } label: {
                Label("Unlock", systemImage: "touchid")
                    .frame(minWidth: 120)
            }
            .buttonStyle(.vaultPrimaryLarge)
            .keyboardShortcut(.defaultAction)
            .disabled(lock.isUnlocking)
            if let error = lock.lastError {
                Text(error)
                    .font(.callout)
                    .foregroundStyle(Theme.danger)
                    .multilineTextAlignment(.center)
            }
        }
        .padding(48)
        .vaultCard(padding: 0)
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.canvas)
        .task { await lock.unlockAtLaunch() }
    }
}

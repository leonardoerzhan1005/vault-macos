import SwiftUI

struct LockView: View {
    @Environment(LockController.self) private var lock

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "lock.shield")
                .font(.system(size: 56, weight: .light))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text("Vault is locked")
                .font(.title2.weight(.semibold))
            Text("Unlock with Touch ID or your Mac password.")
                .foregroundStyle(.secondary)
            Button {
                Task { await lock.unlock() }
            } label: {
                Label("Unlock", systemImage: "touchid")
                    .frame(minWidth: 120)
            }
            .controlSize(.large)
            .keyboardShortcut(.defaultAction)
            .disabled(lock.isUnlocking)
            if let error = lock.lastError {
                Text(error)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
            }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task { await lock.unlockAtLaunch() }
    }
}

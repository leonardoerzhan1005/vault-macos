import SwiftUI
import VaultSecurity
import VaultSFTP

/// First connection: show the fingerprint and ask. Changed key: blocking warning.
struct HostKeySheet: View {
    let challenge: HostKeyChallenge
    let onAnswer: (Bool) -> Void

    private var isChanged: Bool {
        if case .changed = challenge.verdict { return true }
        return false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: isChanged ? "exclamationmark.octagon.fill" : "checkmark.shield")
                    .font(.system(size: 34))
                    .foregroundStyle(isChanged ? .red : .accentColor)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 6) {
                    Text(isChanged ? "Server identity has changed!" : "New server")
                        .font(.title3.weight(.semibold))
                    Text(isChanged
                         ? "The key of \(hostLabel) is different from the one saved earlier. Someone may be intercepting the connection, or the server was reinstalled. Do not continue unless the server's administrator confirms the new fingerprint."
                         : "This is the first connection to \(hostLabel). Check that the fingerprint matches the one your administrator or hosting provider shows.")
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            GroupBox {
                VStack(alignment: .leading, spacing: 6) {
                    if case .changed(let previous) = challenge.verdict {
                        LabeledContent("Saved fingerprint") { mono(previous) }
                        LabeledContent("New fingerprint") { mono(challenge.key.fingerprint).foregroundStyle(.red) }
                    } else {
                        LabeledContent("Fingerprint") { mono(challenge.key.fingerprint) }
                    }
                    LabeledContent("Key type") { Text(challenge.key.keyType) }
                }
                .padding(4)
            }
            HStack {
                Spacer()
                if isChanged {
                    Button("Trust New Key", role: .destructive) { onAnswer(true) }
                    Button("Disconnect") { onAnswer(false) }
                        .keyboardShortcut(.defaultAction)
                } else {
                    Button("Cancel", role: .cancel) { onAnswer(false) }
                        .keyboardShortcut(.cancelAction)
                    Button("Trust and Connect") { onAnswer(true) }
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(20)
        .frame(width: 520)
        .interactiveDismissDisabled()
    }

    private var hostLabel: String {
        challenge.port == 22 ? challenge.host : "\(challenge.host):\(challenge.port)"
    }

    private func mono(_ text: String) -> some View {
        Text(text).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
    }
}

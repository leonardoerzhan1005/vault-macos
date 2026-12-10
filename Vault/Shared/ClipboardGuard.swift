import AppKit

/// Copies text to the pasteboard. Secrets are marked concealed (clipboard managers skip them)
/// and cleared after 30 seconds unless something else was copied meanwhile.
@MainActor
final class ClipboardGuard {
    static let concealedType = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
    private var clearTask: Task<Void, Never>?

    func copy(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    func copySecret(_ secret: String, clearAfter seconds: Int = 30) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(secret, forType: .string)
        pasteboard.setString("", forType: Self.concealedType)
        let changeCount = pasteboard.changeCount
        clearTask?.cancel()
        clearTask = Task {
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            let current = NSPasteboard.general
            if current.changeCount == changeCount { current.clearContents() }
        }
    }
}

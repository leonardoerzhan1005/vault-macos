import AppKit
import SwiftUI

/// Value of a session window: which server, and optionally the folder to start in.
/// `instance` keeps two windows of the same server apart (SwiftUI reuses windows by value).
struct SessionRequest: Codable, Hashable {
    var connectionID: UUID
    var path: String?
    var instance = UUID()

    init(connectionID: UUID, path: String? = nil) {
        self.connectionID = connectionID
        self.path = path
    }
}

struct FocusedSessionKey: FocusedValueKey {
    typealias Value = SessionModel
}

extension FocusedValues {
    var session: SessionModel? {
        get { self[FocusedSessionKey.self] }
        set { self[FocusedSessionKey.self] = newValue }
    }
}

/// Session windows join one native tab group (Window ▸ Show Tab Bar, ⌘T for a new tab).
@MainActor
enum SessionTabs {
    static let identifier = "dev.vault.session"
    static let openInTabsKey = "openServersInTabs"

    static var openInTabs: Bool {
        UserDefaults.standard.object(forKey: openInTabsKey) as? Bool ?? true
    }

    static func adopt(_ window: NSWindow) {
        window.tabbingIdentifier = identifier
        window.tabbingMode = openInTabs ? .preferred : .automatic
        guard openInTabs,
              let host = NSApp.orderedWindows.first(where: {
                  $0 !== window && $0.tabbingIdentifier == identifier && $0.isVisible
              }),
              host.tabbedWindows?.contains(where: { $0 === window }) != true
        else { return }
        host.addTabbedWindow(window, ordered: .above)
        window.makeKeyAndOrderFront(nil)
    }
}

/// Hands the hosting NSWindow to SwiftUI code once it exists.
struct WindowAccessor: NSViewRepresentable {
    let onWindow: @MainActor (NSWindow) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = WindowFinderView()
        view.onWindow = onWindow
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}

final class WindowFinderView: NSView {
    var onWindow: (@MainActor (NSWindow) -> Void)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window, let onWindow else { return }
        self.onWindow = nil
        // Let SwiftUI finish showing the window before moving it into a tab group.
        DispatchQueue.main.async { onWindow(window) }
    }
}

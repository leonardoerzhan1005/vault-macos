import AppKit
import SwiftUI

/// Toolbar menu listing files open in an external editor, with their sync state.
struct EditingMenu: View {
    let editor: RemoteEditController

    var body: some View {
        Menu {
            ForEach(editor.sessions) { session in
                Menu("\(session.name): \(status(session))") {
                    Button("Upload Now") { editor.syncNow(session) }
                    Button("Show Local Copy in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([session.localURL])
                    }
                    Divider()
                    Button("Stop Editing") { editor.stop(session) }
                }
            }
            Divider()
            Button("Stop Editing All") { editor.stopAll() }
        } label: {
            Label("Editing", systemImage: symbol)
        }
        .help("Files open in an editor are uploaded every time you save them")
    }

    private var symbol: String {
        let states = editor.sessions.map(\.state)
        if states.contains(where: { if case .failed = $0 { true } else { false } }) { return "exclamationmark.icloud" }
        if states.contains(.uploading) || states.contains(.downloading) { return "arrow.triangle.2.circlepath.icloud" }
        if states.contains(.waitingForConfirmation) { return "questionmark.circle" }
        return "checkmark.icloud"
    }

    private func status(_ session: EditSession) -> String {
        switch session.state {
        case .downloading: "Downloading…"
        case .watching: "Watching for saves"
        case .uploading: "Uploading…"
        case .synced(let date): "Saved to server at \(date.formatted(date: .omitted, time: .standard))"
        case .failed(let message): "Upload failed: \(message)"
        case .waitingForConfirmation: "Waiting for your confirmation"
        }
    }
}

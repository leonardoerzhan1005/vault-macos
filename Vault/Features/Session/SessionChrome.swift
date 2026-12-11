import AppKit
import SwiftUI
import VaultAudit
import VaultModels
import VaultTransfers

/// Dark shelf across the top of a session window: Sites, this server, and the documents
/// open from it. Same look as the sites shelf, in miniature.
struct SessionShelf: View {
    let model: SessionModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        HStack(alignment: .bottom, spacing: 14) {
            ShelfTile(title: "Sites", isSelected: false) {
                Image(systemName: "square.grid.2x2.fill")
                    .font(.system(size: 20))
                    .foregroundStyle(Classic.blueGradient)
            } action: {
                openWindow(id: "main")
            }
            .help("Show all sites")
            ShelfTile(title: "Files", isSelected: model.selectedDocumentID == nil && !model.showsAudit && !model.showsLoad) {
                VStack(spacing: 2) {
                    Image(systemName: "server.rack").font(.system(size: 16))
                    Text("SFTP").font(.system(size: 7, weight: .bold))
                }
                .foregroundStyle(model.target.color.color ?? Color(white: 0.4))
            } action: {
                model.showFiles()
            }
            .help("Files on \(model.target.name)")
            ShelfTile(title: "Audit", isSelected: model.showsAudit) {
                VStack(spacing: 2) {
                    Image(systemName: "stethoscope").font(.system(size: 16))
                    HStack(spacing: 2) {
                        ForEach([AuditStatus.ok, .warning, .problem], id: \.self) { status in
                            Circle().fill(StatusDot.color(status)).frame(width: 4, height: 4)
                        }
                    }
                }
                .foregroundStyle(Color(white: 0.35))
            } action: {
                model.showAudit()
            }
            .help("What runs on this server and what comes back after a reboot")
            ShelfTile(title: "Load", isSelected: model.showsLoad) {
                VStack(spacing: 2) {
                    Image(systemName: "gauge.with.dots.needle.33percent").font(.system(size: 16))
                    if let stats = model.load.stats {
                        Text("\(Int(((stats.cpu ?? 0) * 100).rounded()))%")
                            .font(.system(size: 7, weight: .bold))
                            .foregroundStyle(StatusDot.color(stats.overallStatus))
                    } else {
                        Text("CPU").font(.system(size: 7, weight: .bold))
                    }
                }
                .foregroundStyle(Color(white: 0.35))
            } action: {
                model.showLoad()
            }
            .help("CPU, memory and disks of this server, live")
            ForEach(model.documents) { document in
                DocumentTile(document: document, isSelected: model.selectedDocumentID == document.id) {
                    model.selectedDocumentID = document.id
                } onClose: {
                    model.closeDocument(document)
                }
            }
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .padding(.bottom, 4)
        .frame(height: 76)
        .background(Classic.shelfGradient)
        .overlay(alignment: .bottom) { Rectangle().fill(Color.black.opacity(0.6)).frame(height: 1) }
    }
}

/// An open document on the shelf: a page with the language badge, a dot when edited,
/// and a close button on hover.
struct DocumentTile: View {
    let document: EditorDocument
    let isSelected: Bool
    let action: () -> Void
    let onClose: () -> Void
    @State private var isHovering = false

    var body: some View {
        ShelfTile(title: document.name, isSelected: isSelected) {
            VStack(spacing: 3) {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(0..<4, id: \.self) { index in
                        Capsule().fill(Color(white: 0.75)).frame(width: CGFloat([26, 20, 30, 16][index]), height: 2)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 6)
                Text(document.language.badge)
                    .font(.system(size: 7, weight: .heavy))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 3)
                    .background(RoundedRectangle(cornerRadius: 2).fill(Classic.blueGradient))
            }
        } action: {
            action()
        }
        .overlay(alignment: .topTrailing) {
            if document.isDirty {
                Circle().fill(Color.orange).frame(width: 7, height: 7)
                    .overlay(Circle().stroke(.white, lineWidth: 1))
                    .offset(x: 2, y: -2)
                    .help("Edited")
            }
        }
        .overlay(alignment: .topLeading) {
            if isHovering {
                Button(action: onClose) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.white, Color.black.opacity(0.7))
                }
                .buttonStyle(.plain)
                .offset(x: -4, y: -4)
                .help("Close \(document.name)")
            }
        }
        .onHover { isHovering = $0 }
        .contextMenu {
            Button("Close") { onClose() }
        }
        .help(document.path.string)
        .accessibilityLabel("\(document.name)\(document.isDirty ? ", edited" : "")")
    }
}

/// A small paper tile with a caption.
struct ShelfTile<Icon: View>: View {
    let title: String
    let isSelected: Bool
    @ViewBuilder let icon: Icon
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 3) {
                ZStack {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(LinearGradient(colors: [.white, Color(white: 0.88)], startPoint: .top, endPoint: .bottom))
                        .shadow(color: .black.opacity(0.5), radius: 3, y: 2)
                    icon
                }
                .frame(width: 52, height: 40)
                .overlay {
                    if isSelected {
                        RoundedRectangle(cornerRadius: 4).stroke(Classic.blueTop, lineWidth: 2).padding(-3)
                    }
                }
                Text(title)
                    .font(.system(size: 10.5, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.7), radius: 0, y: 1)
                    .lineLimit(1)
                    .frame(maxWidth: 76)
            }
        }
        .buttonStyle(.plain)
    }
}

/// Icon strip at the top of the session sidebar.
struct SidebarStrip: View {
    @Binding var tab: SidebarTab
    let badge: Int

    var body: some View {
        HStack(spacing: 2) {
            ForEach(SidebarTab.allCases, id: \.self) { item in
                Button { tab = item } label: {
                    Image(systemName: item.symbol)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(tab == item ? AnyShapeStyle(Classic.blueGradient) : AnyShapeStyle(Color.white.opacity(0.85)))
                        .frame(width: 34, height: 24)
                        .background {
                            if tab == item {
                                RoundedRectangle(cornerRadius: 4).fill(Color.black.opacity(0.35))
                            }
                        }
                        .overlay(alignment: .topTrailing) {
                            if item == .transfers && badge > 0 {
                                Text("\(badge)")
                                    .font(.system(size: 8, weight: .bold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 3)
                                    .background(Capsule().fill(.red))
                            }
                        }
                }
                .buttonStyle(.plain)
                .help(item.title)
                .accessibilityLabel(item.title)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 32)
        .background(Classic.stripGradient)
        .overlay(alignment: .bottom) { Rectangle().fill(Color.black.opacity(0.6)).frame(height: 1) }
    }
}

/// Sidebar "Server" tab: connection facts and files open in an editor.
struct SessionInfoView: View {
    let model: SessionModel
    @Environment(AppEnvironment.self) private var env

    var body: some View {
        Form {
            Section("Server") {
                LabeledContent("Name", value: model.target.name)
                LabeledContent("Address", value: model.target.endpoint.displayName)
                LabeledContent("Sign-in", value: model.target.authType.title)
                if model.target.isProduction {
                    Label("Production server", systemImage: "exclamationmark.shield.fill").foregroundStyle(.red)
                }
                if let command = TerminalLauncher.sshCommand(for: model.target.endpoint) {
                    Button("Copy SSH Command") { env.clipboard.copy(command) }
                }
            }
            Section("Editing") {
                if model.editor.sessions.isEmpty {
                    Text("Files you open with Edit With… in another app appear here and are uploaded every time you save them there.")
                        .foregroundStyle(.secondary)
                }
                ForEach(model.editor.sessions) { session in
                    HStack {
                        Image(systemName: "doc.text")
                        VStack(alignment: .leading) {
                            Text(session.name)
                            Text(EditingStatus.text(session.state)).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Stop") { model.editor.stop(session) }.controlSize(.small)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}

/// Bottom bar of a session window: actions on the left, transfers and status on the right.
struct SessionBottomBar: View {
    let model: SessionModel
    let center: TransferCenter

    var body: some View {
        let transfers = center.snapshots(for: model.windowID)
        ClassicBar(height: 26) {
            Menu {
                if let pane = model.activePane {
                    Button("New Folder") { model.perform(.newFolder, items: [], in: pane) }
                    Button("New File") { model.perform(.newFile, items: [], in: pane) }
                    Divider()
                    Button(pane.showHidden ? "Hide Hidden Files" : "Show Hidden Files") { pane.showHidden.toggle() }
                    Button("Refresh") { pane.refresh() }
                }
            } label: {
                Image(systemName: "gearshape.fill")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.visible)
            .fixedSize()
            .help("Actions")
            if let pane = model.activePane {
                Button {
                    model.perform(.copyURL, items: pane.selectedItems, in: pane)
                } label: {
                    Label("Copy Link", systemImage: "link")
                }
                .buttonStyle(ClassicBarButtonStyle())
                .disabled(pane.kind == .local || pane.selection.isEmpty)
                Button {
                    model.perform(.openInTerminal, items: [], in: pane)
                } label: {
                    Label("Terminal", systemImage: "terminal")
                }
                .buttonStyle(ClassicBarButtonStyle())
            }
            Spacer()
            if transfers.contains(where: \.status.isActive) {
                Button {
                    model.layout = .dual
                    model.sidebarTab = .transfers
                } label: {
                    HStack(spacing: 6) {
                        if let fraction = TransferSummary.fraction(transfers) {
                            ProgressView(value: fraction).progressViewStyle(.linear).frame(width: 80).controlSize(.mini)
                        }
                        Text(TransferSummary.text(transfers))
                    }
                }
                .buttonStyle(ClassicBarButtonStyle())
            }
            Text(statusText).foregroundStyle(.secondary).lineLimit(1)
                .help(failureMessage ?? statusText)
        }
    }

    private var failureMessage: String? {
        if case .failed(let message) = model.state { return message }
        return nil
    }

    private var statusText: String {
        switch model.state {
        case .connected: "Connected"
        case .connecting: "Connecting…"
        case .reconnecting(let attempt): "Reconnecting (\(attempt))…"
        case .failed: "Disconnected"
        case .disconnected, .idle: "Offline"
        }
    }
}

enum EditingStatus {
    static func text(_ state: EditSession.State) -> String {
        switch state {
        case .downloading: "Downloading…"
        case .watching: "Watching for saves"
        case .uploading: "Uploading…"
        case .synced(let date): "Saved to server at \(date.formatted(date: .omitted, time: .standard))"
        case .failed(let message): "Upload failed: \(message)"
        case .waitingForConfirmation: "Waiting for your confirmation"
        }
    }
}

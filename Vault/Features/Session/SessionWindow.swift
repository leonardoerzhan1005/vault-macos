import SwiftData
import SwiftUI
import VaultModels
import VaultSFTP
import VaultStore

/// Window content for one server. Shows the lock screen while the vault is locked.
struct SessionWindow: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(LockController.self) private var lock
    @Environment(\.modelContext) private var context
    @Query private var connections: [Connection]
    let connectionID: UUID?

    init(connectionID: UUID?) {
        self.connectionID = connectionID
        let id = connectionID ?? UUID()
        _connections = Query(filter: #Predicate<Connection> { $0.id == id })
    }

    var body: some View {
        Group {
            if lock.isLocked {
                LockView()
            } else if let connection = connections.first {
                SessionView(target: SessionTarget(connection))
                    .navigationTitle(connection.name)
                    .navigationSubtitle(connection.address)
            } else {
                ContentUnavailableView("Server not found", systemImage: "questionmark.folder",
                                       description: Text("It may have been deleted."))
            }
        }
        .frame(minWidth: 640, minHeight: 360)
    }
}

struct SessionView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.modelContext) private var context
    @State private var model: SessionModel

    init(target: SessionTarget) {
        _model = State(initialValue: SessionModel(target: target))
    }

    var body: some View {
        VStack(spacing: 0) {
            if model.target.isProduction || model.target.color != .none {
                Rectangle()
                    .fill(model.target.isProduction ? Color.red : (model.target.color.color ?? .clear))
                    .frame(height: model.target.isProduction ? 5 : 3)
                    .overlay(alignment: .center) {
                        if model.target.isProduction {
                            Text("PRODUCTION").font(.system(size: 8, weight: .heavy)).foregroundStyle(.white)
                        }
                    }
                    .accessibilityLabel(model.target.isProduction ? "Production server" : "Server color")
            }
            content
        }
        .sheet(item: Binding(get: { model.hostKeyChallenge }, set: { if $0 == nil { model.answerHostKey(false) } })) { challenge in
            HostKeySheet(challenge: challenge) { model.answerHostKey($0) }
        }
        .task {
            model.onVisit = { path in recordVisit(path) }
            await model.start(env: env)
            markConnected()
        }
        .onDisappear {
            let model = model
            Task { await model.close() }
        }
    }

    @ViewBuilder
    private var content: some View {
        if let pane = model.pane {
            RemotePaneView(pane: pane, state: model.state)
        } else if let error = model.connectError {
            ContentUnavailableView {
                Label("Could not connect", systemImage: "exclamationmark.triangle")
            } description: {
                Text(error)
            } actions: {
                Button("Try Again") { Task { await model.retry(env: env) } }
                    .keyboardShortcut(.defaultAction)
            }
        } else {
            VStack(spacing: 10) {
                ProgressView()
                Text("Connecting to \(model.target.endpoint.displayName)…").foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func markConnected() {
        guard model.pane != nil else { return }
        let id = model.target.connectionID
        let descriptor = FetchDescriptor<Connection>(predicate: #Predicate { $0.id == id })
        if let connection = try? context.fetch(descriptor).first {
            connection.lastConnected = .now
            try? context.save()
        }
    }

    private func recordVisit(_ path: RemotePath) {
        let id = model.target.connectionID
        let value = path.string
        let descriptor = FetchDescriptor<RecentPath>(predicate: #Predicate { $0.connectionID == id && $0.path == value })
        if let existing = try? context.fetch(descriptor).first {
            existing.visitedAt = .now
        } else {
            context.insert(RecentPath(connectionID: id, path: value))
        }
        try? context.save()
    }
}

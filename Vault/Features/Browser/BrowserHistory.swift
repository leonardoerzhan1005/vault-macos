import VaultModels

/// Back/forward stacks for a pane, like Finder.
struct BrowserHistory: Equatable {
    private(set) var back: [RemotePath] = []
    private(set) var forward: [RemotePath] = []

    var canGoBack: Bool { !back.isEmpty }
    var canGoForward: Bool { !forward.isEmpty }

    mutating func visit(from current: RemotePath, to next: RemotePath) {
        guard current != next else { return }
        back.append(current)
        if back.count > 200 { back.removeFirst() }
        forward.removeAll()
    }

    mutating func goBack(from current: RemotePath) -> RemotePath? {
        guard let previous = back.popLast() else { return nil }
        forward.append(current)
        return previous
    }

    mutating func goForward(from current: RemotePath) -> RemotePath? {
        guard let next = forward.popLast() else { return nil }
        back.append(current)
        return next
    }
}

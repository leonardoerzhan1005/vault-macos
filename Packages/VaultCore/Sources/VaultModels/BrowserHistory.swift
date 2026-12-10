/// Back/forward stacks for a pane, like Finder.
public struct BrowserHistory: Equatable, Sendable {
    public init() {}

    public private(set) var back: [RemotePath] = []
    public private(set) var forward: [RemotePath] = []

    public var canGoBack: Bool { !back.isEmpty }
    public var canGoForward: Bool { !forward.isEmpty }

    public mutating func visit(from current: RemotePath, to next: RemotePath) {
        guard current != next else { return }
        back.append(current)
        if back.count > 200 { back.removeFirst() }
        forward.removeAll()
    }

    public mutating func goBack(from current: RemotePath) -> RemotePath? {
        guard let previous = back.popLast() else { return nil }
        forward.append(current)
        return previous
    }

    public mutating func goForward(from current: RemotePath) -> RemotePath? {
        guard let next = forward.popLast() else { return nil }
        back.append(current)
        return next
    }
}

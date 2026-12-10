import VaultModels

/// Everything a user can do to items in a pane, from the context menu, keys or toolbar.
enum FileAction: Hashable {
    case open
    case rename
    case duplicate
    case delete
    case permissions
    case copyPath
    case copyURL
    case newFolder
    case newFile
    /// Copy to the folder shown in the other pane (download or upload).
    case transferToOtherPane
    case refresh
    case openInTerminal
    /// Space: toggle the Quick Look panel.
    case quickLook
    /// Selection moved while Quick Look is open.
    case quickLookFollow
    /// Open in the preferred editor; remote files are uploaded on every save.
    case edit
    /// Pick the editor first (remembered for next time).
    case editWith
}

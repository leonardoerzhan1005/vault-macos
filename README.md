# Vault

Native macOS SFTP/SSH client with a Touch ID–protected connection vault.
Swift 6, SwiftUI + AppKit, macOS 14+.

## Build

Requirements: Xcode 16.3+, [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).

```sh
cp Config/Local.xcconfig.example Config/Local.xcconfig   # set DEVELOPMENT_TEAM
make build        # xcodegen + xcodebuild
make run          # build and open the app
make test         # VaultCore unit tests (swift test)
make it           # integration tests against Docker OpenSSH (stage 2+)
```

Signing with your team is required for the Keychain access group, App Group and
Secure Enclave. CI builds unsigned.

## Layout

- `Packages/VaultCore` — UI-free core, shared with the future File Provider extension:
  `VaultModels`, `VaultStore` (SwiftData), `VaultSecurity` (Keychain, Touch ID, keys,
  signing, backups), `VaultImport` (ssh config, backups), `VaultSFTP` (Citadel session,
  pipelined SFTP), `VaultCache` (stale-while-revalidate listings), `VaultLocal` (Mac file
  system), `VaultTransfers` (queue, resume, conflicts), `VaultAgent` (ssh-agent socket).
- `Vault/` — the app (MVVM, SwiftUI with AppKit where needed).
- `IntegrationTests/` — Docker OpenSSH server.

## Security rules

- Secrets live only in the Data Protection Keychain (`.userPresence`), never in
  SwiftData, UserDefaults, logs or files.
- Logs use `os.Logger`; hosts and paths are `.private`, secrets are never logged.

## Shortcuts

| Keys | Action |
|------|--------|
| ⌘K | Go to: servers, recent folders, commands, `/path` |
| ⌘O / double-click | Connect |
| ⌘T | New tab of the same server |
| Space | Quick Look |
| ⌘E | Edit in the preferred editor (uploads on every save) |
| ⌘↓ / ⌘↑ | Open / enclosing folder |
| Return | Rename |
| ⌘⌫ | Delete (local: Move to Trash) |
| ⇧⌘N | New folder |
| ⇧⌘. | Show hidden files |
| ⌘R | Refresh |
| ⌃⌘T | Terminal in this folder |
| ⌥⌘T | Transfers |

## ssh-agent

Settings → SSH Agent → turn it on, then add the shown `IdentityAgent` line to
`~/.ssh/config`. Every signature asks for Touch ID; nothing is offered while Vault is locked.

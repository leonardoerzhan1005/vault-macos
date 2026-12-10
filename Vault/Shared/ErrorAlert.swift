import SwiftUI

extension View {
    /// Shows `AppEnvironment.presentedError` as a standard alert.
    /// The main window passes `onlyWithoutSheet: true` so the alert appears in the open sheet instead.
    func vaultErrorAlert(_ env: AppEnvironment, onlyWithoutSheet: Bool = false) -> some View {
        modifier(VaultErrorAlert(env: env, onlyWithoutSheet: onlyWithoutSheet))
    }
}

private struct VaultErrorAlert: ViewModifier {
    @Bindable var env: AppEnvironment
    let onlyWithoutSheet: Bool

    func body(content: Content) -> some View {
        content.alert(
            env.presentedError?.title ?? "",
            isPresented: Binding(
                get: { env.presentedError != nil && (!onlyWithoutSheet || env.activeSheet == nil) },
                set: { if !$0 { env.presentedError = nil } }),
            presenting: env.presentedError
        ) { _ in
            Button("OK", role: .cancel) {}
        } message: { error in
            Text(error.message)
        }
    }
}

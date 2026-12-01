import SwiftUI

/// Where `AccountsListView` should appear from. Sheets layer on top of the
/// current view; `.push` requires the caller to own a `NavigationStack`.
enum AccountSwitcherPresentation {
    case sheet
    case push
}

/// Whether "Log out current" should appear in the action sheet. The chat
/// list passes `.allowed` (authState == .ready); every auth view passes
/// `.suppressed` because there's no signed-in session to log out from.
enum AccountSwitcherLogoutAffordance {
    case allowed
    case suppressed
}

private struct AccountSwitcherSheetModifier: ViewModifier {
    let presentation: AccountSwitcherPresentation
    let logoutAffordance: AccountSwitcherLogoutAffordance
    let showsToolbarButton: Bool

    @Environment(AccountManager.self) private var manager
    @State private var showActionSheet = false
    @State private var showLogoutConfirm = false
    @State private var showAccountsList = false

    func body(content: Content) -> some View {
        // The visible entry point is the toolbar "Accounts" button (App Review 5.6: nothing reachable only by a
        // hidden gesture). The whole-screen long press below is only an extra shortcut to the same dialog.
        // `.simultaneousGesture(LongPressGesture(...))` instead of
        // `.onLongPressGesture { ... }` so taps on interactive children
        // (e.g. `SecureField` in `PasswordEntryView`, the row buttons in
        // `ChatListView`'s List) keep working. The `.onLongPressGesture`
        // form swallows tap delivery to descendants; the simultaneous
        // form lets both gestures fire independently.
        withAccountsButton(content)
            .simultaneousGesture(
                LongPressGesture(minimumDuration: 0.6)
                    .onEnded { _ in
                        // Only a shortcut to a dialog that also has a visible button on this screen.
                        if hasVisibleButton {
                            showActionSheet = true
                        }
                    }
            )
            .confirmationDialog(
                "Accounts",
                isPresented: $showActionSheet,
                titleVisibility: .hidden
            ) {
                Button("Switch account…") {
                    showAccountsList = true
                }
                if logoutAffordance == .allowed {
                    Button("Log out current", role: .destructive) {
                        showLogoutConfirm = true
                    }
                }
                Button("Cancel", role: .cancel) {}
            }
            .confirmationDialog(
                "Log out?",
                isPresented: $showLogoutConfirm,
                titleVisibility: .visible
            ) {
                Button("Log out", role: .destructive) {
                    Task { await manager.removeActive() }
                }
                Button("Cancel", role: .cancel) {}
            }
            .modifier(
                AccountsListPresenter(
                    presentation: presentation,
                    isPresented: $showAccountsList
                )
            )
    }

    /// Sign-in screens have no navigation bar: there the button sits at the bottom, and only when another account
    /// exists to switch to (with one account the dialog has nothing to offer, so there is no button and no gesture).
    private var showsBottomButton: Bool {
        return !showsToolbarButton && manager.accounts.count > 1
    }

    private var hasVisibleButton: Bool {
        return showsToolbarButton || showsBottomButton
    }

    /// The button that opens the accounts dialog: in the toolbar for callers inside a `NavigationStack` with a
    /// visible bar, otherwise at the bottom of the screen (see `showsBottomButton`).
    @ViewBuilder
    private func withAccountsButton(_ content: Content) -> some View {
        if showsBottomButton {
            content.safeAreaInset(edge: .bottom) {
                Button {
                    showActionSheet = true
                } label: {
                    Label("Accounts", systemImage: "person.2")
                        .font(.footnote)
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("accountsBottomButton")
            }
        } else if showsToolbarButton {
            content.toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        showActionSheet = true
                    } label: {
                        Label("Accounts", systemImage: "person.2")
                    }
                    .accessibilityIdentifier("accountsToolbarButton")
                }
            }
        } else {
            content
        }
    }
}

/// Inner modifier whose job is to pick `.sheet` vs. `.navigationDestination`.
/// Splitting it out keeps `AccountSwitcherSheetModifier.body` readable.
private struct AccountsListPresenter: ViewModifier {
    let presentation: AccountSwitcherPresentation
    @Binding var isPresented: Bool

    func body(content: Content) -> some View {
        switch presentation {
        case .sheet:
            content.sheet(isPresented: $isPresented) {
                NavigationStack {
                    AccountsListView()
                }
            }
        case .push:
            content.navigationDestination(isPresented: $isPresented) {
                AccountsListView()
            }
        }
    }
}

extension View {
    /// Adds the accounts dialog (switch account, log out): a visible toolbar
    /// "Accounts" button when `toolbarButton` is true, plus a whole-screen long
    /// press as an extra shortcut. Pass `.suppressed` for `logoutAffordance` on
    /// any view where no signed-in session exists yet.
    func accountSwitcherSheet(
        presentation: AccountSwitcherPresentation,
        logoutAffordance: AccountSwitcherLogoutAffordance,
        toolbarButton: Bool = false
    ) -> some View {
        modifier(AccountSwitcherSheetModifier(
            presentation: presentation,
            logoutAffordance: logoutAffordance,
            showsToolbarButton: toolbarButton
        ))
    }
}

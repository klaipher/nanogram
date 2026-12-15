import Foundation
import Observation
import OSLog
@preconcurrency import TDShim

/// App-root orchestrator: owns the account registry and the single live
/// `TDClient`. Inactive accounts are merely on-disk database dirs.
@Observable
@MainActor
final class AccountManager: TDClientLifecycleDelegate {

    private(set) var accounts: [Account]
    private(set) var activeAccountId: UUID?
    private(set) var activeClient: TDClient?
    private(set) var lastError: String?
    /// accounts.json exists but could not be read or decoded. Nothing may create an account or write
    /// the registry until a later read succeeds: the TDLib databases are still on disk.
    private(set) var registryUnavailable = false

    private let registry: AccountRegistry
    private let factory: TDClientFactory
    private let environment: [String: String]
    private let accountDirectoryRemover: (UUID) -> Void
    private let now: () -> Foundation.Date
    private let closeClient: @MainActor (TDClient) async -> Void
    private let logger = Logger(watchCategory: "accounts")
    /// The last queued account operation; see `serialized`.
    private var operationTail: Task<Void, Never>?
    private var isSceneActive = true

    init(
        registry: AccountRegistry,
        factory: TDClientFactory,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        accountDirectoryRemover: ((UUID) -> Void)? = nil,
        now: @escaping () -> Foundation.Date = { Foundation.Date() },
        closeClient: (@MainActor (TDClient) async -> Void)? = nil
    ) {
        self.registry = registry
        self.factory = factory
        self.environment = environment
        self.now = now
        self.closeClient = closeClient ?? { client in
            await client.close()
            await client.awaitClosed()
        }
        self.accountDirectoryRemover = accountDirectoryRemover ?? { id in
            TDLibStorage.removeStorage(accountId: id, roots: .production)
        }
        self.accounts = []
        self.activeAccountId = nil
    }

    /// Loads the registry and brings up the active client (if any). On a
    /// truly fresh launch with `TGWATCH_USE_TEST_DC=1` set, seeds and starts
    /// a test-DC account so the smoke harness sees QR immediately. All
    /// work here is synchronous so callers (and tests) can read post-state
    /// without awaiting.
    func bootstrap() {
        guard activeClient == nil, accounts.isEmpty, activeAccountId == nil else {
            logger.warning("bootstrap called twice — ignoring")
            return
        }
        var state: AccountRegistryState
        do {
            state = try registry.load()
        } catch is AccountRegistry.UndecodableError {
            // The registry is kept as accounts.json.bak. With databases on disk they are the truth;
            // with none there is nothing to lose and this is a fresh start.
            WatchEventJournal.shared.record("accounts", "bootstrap", detail: "registry undecodable, kept as backup")
            state = .empty
        } catch {
            let nsError = error as NSError
            logger.warning("registry load failed: \(error.localizedDescription, privacy: .public) — not creating an account")
            WatchEventJournal.shared.record("accounts", "bootstrap", detail: "registry unreadable \(nsError.domain) \(nsError.code)")
            registryUnavailable = true
            lastError = "Couldn't read account list."
            return
        }
        if registryUnavailable { lastError = nil }
        registryUnavailable = false
        self.accounts = state.accounts
        self.activeAccountId = state.activeAccountId
        WatchEventJournal.shared.record("accounts", "bootstrap", detail: "loaded \(state.accounts.count) accounts")

        if accounts.isEmpty, rebuildFromDatabases(reason: "registry empty") {
            return
        }

        if accounts.isEmpty, shouldSeedTestDcAccountFromEnv() {
            appendAndStart(account: makeNewAccount(useTestDc: true))
            return
        }

        // Accounts but no (or a dangling) active id used to leave no client and a bootstrap view that waited
        // for an account it could never create. Start the most recently used one.
        if !accounts.isEmpty, !accounts.contains(where: { $0.id == activeAccountId }),
           let recent = accounts.max(by: { $0.lastActiveAt < $1.lastActiveAt }) {
            WatchEventJournal.shared.record("accounts", "bootstrap", detail: "no active account in the registry, picked the most recent")
            activeAccountId = recent.id
            persist()
        }

        if let id = activeAccountId, let account = accounts.first(where: { $0.id == id }) {
            startClient(for: account)
        }
    }

    /// Ensures at least one account exists by creating and starting a fresh
    /// **Production** account when the registry is empty and no client is
    /// active. Idempotent — the guard makes repeat calls safe — and
    /// synchronous like `bootstrap()` so callers/tests can read post-state
    /// without awaiting. Drives the no-welcome auto-QR flow: whenever
    /// `activeClient` is nil, `AccountBootstrapView` calls this to land the
    /// app on QR login. Persist-failure handling (revert + `lastError`) is
    /// inherited from `appendAndStart`.
    func ensureAccountExists() {
        if registryUnavailable {
            // The file may be readable now (first unlock happened, transient I/O error).
            bootstrap()
        }
        guard !registryUnavailable, accounts.isEmpty, activeClient == nil else { return }
        if rebuildFromDatabases(reason: "no registry") { return }
        WatchEventJournal.shared.record("accounts", "new account", detail: "no registry and no database on disk")
        appendAndStart(account: makeNewAccount(useTestDc: false))
    }

    /// Adds a new account, persists, makes it active, and brings up a
    /// fresh `TDClient` against its (empty) database directory. The
    /// previous active account (if any) is **closed**, not logged out —
    /// its server-side session and on-disk db stay intact.
    func addAccount(useTestDc: Bool) async {
        await serialized {
            await self.closePreviousIfAny()
            self.appendAndStart(account: self.makeNewAccount(useTestDc: useTestDc))
        }
    }

    /// Closes the current client and starts the chosen account's client.
    /// Same close-not-logOut semantics as `addAccount`.
    func switchTo(accountId: UUID) async {
        await serialized { await self.performSwitch(to: accountId) }
    }

    /// Forwards the app's scene phase to the live client (and to any client started later).
    func setSceneActive(_ active: Bool) {
        isSceneActive = active
        activeClient?.setSceneActive(active)
    }

    /// Runs account operations one at a time. Each closes one TDLib client and starts another
    /// across suspension points; two overlapping ones (a double tap while the first close is
    /// still waiting on TDLib) would start two clients on one database and drop the first
    /// without closing it.
    private func serialized(_ operation: @escaping @MainActor () async -> Void) async {
        let previous = operationTail
        let task = Task { @MainActor in
            await previous?.value
            await operation()
        }
        operationTail = task
        await task.value
    }

    private func performSwitch(to accountId: UUID) async {
        guard accountId != activeAccountId else { return }
        guard let account = accounts.first(where: { $0.id == accountId }) else { return }
        await closePreviousIfAny()
        activeAccountId = account.id
        updateLastActive(account.id)
        persist()
        startClient(for: account)
    }

    /// Logs out + removes the on-disk dir for the active account, picks
    /// the next-most-recently-active among the survivors, brings it up.
    /// Uses `logOut()` (not `close()`) so the server-side session is
    /// destroyed for the removed account.
    func removeActive() async {
        await serialized { await self.performRemoveActive() }
    }

    private func performRemoveActive() async {
        guard let id = activeAccountId else { return }
        if let current = activeClient {
            await current.logOut()
            await current.awaitClosed()
        }
        activeClient = nil
        accounts.removeAll { $0.id == id }
        accountDirectoryRemover(id)
        if let next = accounts.sorted(by: { $0.lastActiveAt > $1.lastActiveAt }).first {
            activeAccountId = next.id
            persist()
            startClient(for: next)
        } else {
            activeAccountId = nil
            persist()
        }
    }

    /// Removes an inactive account. No client teardown needed.
    func remove(accountId: UUID) async {
        await serialized { await self.performRemove(accountId: accountId) }
    }

    private func performRemove(accountId: UUID) async {
        guard accountId != activeAccountId else {
            await performRemoveActive()
            return
        }
        accounts.removeAll { $0.id == accountId }
        accountDirectoryRemover(accountId)
        persist()
    }

    // MARK: TDClientLifecycleDelegate

    func tdClient(_ client: TDClient, didFetchMe me: User) {
        // Guard against stale callbacks from a previously-active client
        // (e.g., a getMe in flight when the user switched accounts).
        guard client.account.id == activeAccountId else { return }
        guard let idx = accounts.firstIndex(where: { $0.id == client.account.id }) else { return }
        var updated = accounts[idx]
        let first = me.firstName
        let last = me.lastName
        let combined = [first, last].filter { !$0.isEmpty }.joined(separator: " ")
        updated.displayName = combined.isEmpty ? nil : combined
        updated.phoneNumber = me.phoneNumber.isEmpty ? nil : me.phoneNumber
        updated.userId = Int64(me.id)
        accounts[idx] = updated
        persist()
    }

    func tdClient(_ client: TDClient, didDestroyItselfWithReason reason: TDClientDestroyReason) {
        switch reason {
        case .stuckLoggingOut:
            // Identity-check: the watchdog can fire after switchTo already moved
            // on. Only act if the destroyed client is still the active account.
            guard client.account.id == activeAccountId else { return }
            // Capture target id at delegate time, then re-verify inside the
            // Task body: `Task { await ... }` suspends, and activeAccountId
            // can flip between scheduling and execution.
            let target = client.account.id
            Task { [weak self] in
                guard let self else { return }
                await self.serialized {
                    guard self.activeAccountId == target else { return }
                    await self.performRemoveActive()
                }
            }
        }
    }

    // MARK: Private

    /// Rebuilds the registry from `<uuid>` directories that hold a TDLib database, most recently used
    /// first active. Returns false when there is none (a fresh install).
    @discardableResult
    private func rebuildFromDatabases(reason: String) -> Bool {
        let found = registry.orphanedAccounts().sorted { $0.lastActiveAt > $1.lastActiveAt }
        guard let first = found.first else { return false }
        WatchEventJournal.shared.record("accounts", "rebuilt registry", detail: "\(found.count) databases (\(reason))")
        accounts = found
        activeAccountId = first.id
        persist()
        startClient(for: first)
        return true
    }

    private func startClient(for account: Account) {
        let client = factory.make(account: account, delegate: self)
        client.setSceneActive(isSceneActive)
        activeClient = client
        client.start()
    }

    private func closePreviousIfAny() async {
        guard let current = activeClient else { return }
        await closeClient(current)
        activeClient = nil
    }

    private func makeNewAccount(useTestDc: Bool) -> Account {
        Account(
            id: UUID(),
            useTestDc: useTestDc,
            displayName: nil,
            phoneNumber: nil,
            userId: nil,
            createdAt: now(),
            lastActiveAt: now()
        )
    }

    /// Appends the account, makes it active, persists, and starts its
    /// `TDClient`. On persist failure, reverts in-memory state to match
    /// the (failed) disk write so the user doesn't see a phantom account
    /// that disappears on next launch. The user sees `lastError` in
    /// `AccountsListView` / `AccountBootstrapView` and can retry.
    private func appendAndStart(account: Account) {
        let previousAccounts = accounts
        let previousActiveId = activeAccountId
        accounts.append(account)
        activeAccountId = account.id
        guard persist() else {
            accounts = previousAccounts
            activeAccountId = previousActiveId
            return
        }
        startClient(for: account)
    }

    /// Returns true on success, false on save failure. On failure
    /// `lastError` is set to a user-facing string. On success `lastError`
    /// is cleared so transient hiccups don't show forever.
    @discardableResult
    private func persist() -> Bool {
        let state = AccountRegistryState(version: 1, activeAccountId: activeAccountId, accounts: accounts)
        do {
            try registry.save(state)
            lastError = nil
            return true
        } catch {
            logger.warning("registry save failed: \(error.localizedDescription, privacy: .public)")
            lastError = "Couldn't save account list."
            return false
        }
    }

    private func updateLastActive(_ id: UUID) {
        guard let idx = accounts.firstIndex(where: { $0.id == id }) else { return }
        accounts[idx].lastActiveAt = now()
    }

    private func shouldSeedTestDcAccountFromEnv() -> Bool {
#if DEBUG
        return environment["TGWATCH_USE_TEST_DC"] == "1"
#else
        return false
#endif
    }
}

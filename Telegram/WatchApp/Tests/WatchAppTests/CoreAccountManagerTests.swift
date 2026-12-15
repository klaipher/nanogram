import XCTest
@preconcurrency import TDShim
@testable import tgwatch_Watch_App

enum CoreAccountFixtures {
    static func account(id: UUID = UUID(), activeAt seconds: TimeInterval = 0) -> Account {
        Account(
            id: id, useTestDc: false, displayName: nil, phoneNumber: nil, userId: nil,
            createdAt: Date(timeIntervalSince1970: 0), lastActiveAt: Date(timeIntervalSince1970: seconds)
        )
    }
}

/// Builds clients that never reach TDLib: the tests run with placeholder credentials, so
/// `TDClient.start()` stops at the credentials check before creating a TDLib client.
@MainActor
private final class RecordingFactory: TDClientFactory {
    private(set) var made: [UUID] = []
    func make(account: Account, delegate: TDClientLifecycleDelegate) -> TDClient {
        made.append(account.id)
        return TDClient(account: account, makeClient: { _ in
            fatalError("TDLib is not used in these tests")
        }, delegate: delegate)
    }
}

/// Holds every close until `open()`, like TDLib taking its time to reach `closed`.
@MainActor
private final class CloseGate {
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var isOpen = false
    private(set) var closed: [UUID] = []
    var closeCount: Int { closed.count }

    func close(_ client: TDClient) async {
        closed.append(client.account.id)
        if isOpen { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        isOpen = true
        waiters.forEach { $0.resume() }
        waiters.removeAll()
    }
}

@MainActor
final class CoreAccountManagerTests: XCTestCase {

    override func setUp() async throws {
        guard case .failure = validateSecrets(apiId: Secrets.apiId, apiHash: Secrets.apiHash) else {
            throw XCTSkip("needs placeholder credentials (TG_API_ID=0) so no TDLib client starts")
        }
    }

    private func makeManager(
        accounts: [Account], active: UUID?, factory: RecordingFactory, gate: CloseGate
    ) throws -> AccountManager {
        let initial = try JSONEncoder().encode(AccountRegistryState(version: 1, activeAccountId: active, accounts: accounts))
        let registry = AccountRegistry(
            readData: { initial },
            writeData: { _, _ in }
        )
        return AccountManager(
            registry: registry,
            factory: factory,
            environment: [:],
            accountDirectoryRemover: { _ in },
            closeClient: { await gate.close($0) }
        )
    }

    /// A double tap on an account row while the current client is still closing.
    func testOverlappingSwitchesToOneAccountStartOneClient() async throws {
        let a = CoreAccountFixtures.account(activeAt: 2)
        let b = CoreAccountFixtures.account(activeAt: 1)
        let factory = RecordingFactory()
        let gate = CloseGate()
        let manager = try makeManager(accounts: [a, b], active: a.id, factory: factory, gate: gate)
        manager.bootstrap()
        XCTAssertEqual(factory.made, [a.id])

        let first = Task { await manager.switchTo(accountId: b.id) }
        let second = Task { await manager.switchTo(accountId: b.id) }
        for _ in 0..<10 { await Task.yield() }
        gate.open()
        await first.value
        await second.value

        XCTAssertEqual(factory.made, [a.id, b.id], "one client per account")
        XCTAssertEqual(gate.closeCount, 1, "the previous client is closed once")
        XCTAssertEqual(manager.activeAccountId, b.id)
        XCTAssertEqual(manager.activeClient?.account.id, b.id)
    }

    /// Switching to A then B quickly ends on B, with A's client closed rather than dropped.
    func testOverlappingSwitchesToDifferentAccountsCloseEachClient() async throws {
        let a = CoreAccountFixtures.account(activeAt: 3)
        let b = CoreAccountFixtures.account(activeAt: 2)
        let c = CoreAccountFixtures.account(activeAt: 1)
        let factory = RecordingFactory()
        let gate = CloseGate()
        let manager = try makeManager(accounts: [a, b, c], active: a.id, factory: factory, gate: gate)
        manager.bootstrap()

        let first = Task { await manager.switchTo(accountId: b.id) }
        let second = Task { await manager.switchTo(accountId: c.id) }
        for _ in 0..<10 { await Task.yield() }
        gate.open()
        await first.value
        await second.value

        XCTAssertEqual(factory.made, [a.id, b.id, c.id])
        XCTAssertEqual(gate.closed, [a.id, b.id], "b is closed, not dropped")
        XCTAssertEqual(manager.activeClient?.account.id, c.id)
    }

    func testSceneStateReachesClientsStartedLater() async throws {
        let a = CoreAccountFixtures.account(activeAt: 2)
        let b = CoreAccountFixtures.account(activeAt: 1)
        let factory = RecordingFactory()
        let gate = CloseGate()
        gate.open()
        let manager = try makeManager(accounts: [a, b], active: a.id, factory: factory, gate: gate)
        manager.setSceneActive(false)
        manager.bootstrap()
        XCTAssertEqual(manager.activeClient?.isSceneActive, false)

        await manager.switchTo(accountId: b.id)
        XCTAssertEqual(manager.activeClient?.isSceneActive, false)

        manager.setSceneActive(true)
        XCTAssertEqual(manager.activeClient?.isSceneActive, true)
    }

    // MARK: Registry never falls back to a new account while a TDLib database exists

    private final class RegistryDouble: @unchecked Sendable {
        var readResult: Result<Data, Error>
        var written: [Data] = []
        var backups: [Data] = []
        var copiesKept = 0
        var events: [String] = []
        var orphans: [Account] = []
        init(_ read: Result<Data, Error>) { readResult = read }

        var registry: AccountRegistry {
            AccountRegistry(
                readData: { try self.readResult.get() },
                writeData: { data, _ in self.written.append(data); self.events.append("write") },
                backupData: { self.backups.append($0) },
                keepCopyOfCurrent: { self.copiesKept += 1; self.events.append("copy") },
                orphanedAccounts: { self.orphans }
            )
        }
    }

    private func manager(_ double: RegistryDouble, factory: RecordingFactory) -> AccountManager {
        AccountManager(registry: double.registry, factory: factory, environment: [:], accountDirectoryRemover: { _ in })
    }

    private var noPermission: NSError { NSError(domain: NSCocoaErrorDomain, code: NSFileReadNoPermissionError) }
    private var noSuchFile: NSError { NSError(domain: NSCocoaErrorDomain, code: NSFileReadNoSuchFileError) }

    func testUnreadableRegistryDoesNotCreateAnAccountOrWrite() {
        let double = RegistryDouble(.failure(noPermission))
        let factory = RecordingFactory()
        let manager = manager(double, factory: factory)
        manager.bootstrap()
        manager.ensureAccountExists()
        XCTAssertTrue(manager.registryUnavailable)
        XCTAssertTrue(factory.made.isEmpty)
        XCTAssertTrue(double.written.isEmpty, "never overwrite a registry that could not be read")
        XCTAssertNotNil(manager.lastError)
    }

    func testUnreadableRegistryRecoversWhenItBecomesReadable() throws {
        let a = CoreAccountFixtures.account(activeAt: 1)
        let double = RegistryDouble(.failure(noPermission))
        let factory = RecordingFactory()
        let manager = manager(double, factory: factory)
        manager.bootstrap()
        double.readResult = .success(try JSONEncoder().encode(AccountRegistryState(version: 1, activeAccountId: a.id, accounts: [a])))
        manager.ensureAccountExists()
        XCTAssertFalse(manager.registryUnavailable)
        XCTAssertEqual(factory.made, [a.id])
        XCTAssertNil(manager.lastError)
    }

    func testUndecodableRegistryIsBackedUpAndRebuiltFromDatabaseDirectories() {
        let orphan = CoreAccountFixtures.account(activeAt: 5)
        let garbage = Data("{not json".utf8)
        let double = RegistryDouble(.success(garbage))
        double.orphans = [orphan]
        let factory = RecordingFactory()
        let manager = manager(double, factory: factory)
        manager.bootstrap()
        XCTAssertEqual(double.backups, [garbage])
        XCTAssertEqual(manager.accounts.map(\.id), [orphan.id])
        XCTAssertEqual(factory.made, [orphan.id])
    }

    func testMissingRegistryWithDatabaseDirectoryRebuildsInsteadOfNewAccount() {
        let orphan = CoreAccountFixtures.account(activeAt: 5)
        let double = RegistryDouble(.failure(noSuchFile))
        double.orphans = [orphan]
        let factory = RecordingFactory()
        let manager = manager(double, factory: factory)
        manager.bootstrap()
        manager.ensureAccountExists()
        XCTAssertEqual(factory.made, [orphan.id])
        XCTAssertEqual(manager.accounts.count, 1)
    }

    func testTrulyFreshInstallStillCreatesAnAccount() {
        let double = RegistryDouble(.failure(noSuchFile))
        let factory = RecordingFactory()
        let manager = manager(double, factory: factory)
        manager.bootstrap()
        manager.ensureAccountExists()
        XCTAssertEqual(factory.made.count, 1)
        XCTAssertEqual(manager.accounts.count, 1)
    }

    // MARK: Rebuilt registry is persisted; registry without an active account

    func testRebuiltRegistryIsPersistedWithTheNewestDatabaseActive() throws {
        let older = CoreAccountFixtures.account(activeAt: 5)
        let newer = CoreAccountFixtures.account(activeAt: 9)
        let double = RegistryDouble(.failure(noSuchFile))
        double.orphans = [older, newer]
        let factory = RecordingFactory()
        let manager = manager(double, factory: factory)
        manager.bootstrap()
        XCTAssertEqual(factory.made, [newer.id], "the most recently used database comes back first")
        let saved = try JSONDecoder().decode(AccountRegistryState.self, from: try XCTUnwrap(double.written.last))
        XCTAssertEqual(Set(saved.accounts.map(\.id)), [older.id, newer.id])
        XCTAssertEqual(saved.activeAccountId, newer.id)
    }

    func testUndecodableRegistryWithoutDatabaseKeepsBackupAndCreatesExactlyOneAccount() {
        let garbage = Data("{not json".utf8)
        let double = RegistryDouble(.success(garbage))
        let factory = RecordingFactory()
        let manager = manager(double, factory: factory)
        manager.bootstrap()
        manager.ensureAccountExists()
        manager.ensureAccountExists()
        XCTAssertEqual(double.backups, [garbage])
        XCTAssertEqual(factory.made.count, 1)
        XCTAssertEqual(manager.accounts.count, 1)
    }

    /// accounts.json lists accounts but no (or a dangling) active id: the bootstrap view used to hang on "Preparing...".
    func testRegistryWithAccountsButNoActiveIdStartsTheMostRecentOne() throws {
        let older = CoreAccountFixtures.account(activeAt: 1)
        let newer = CoreAccountFixtures.account(activeAt: 7)
        let data = try JSONEncoder().encode(AccountRegistryState(version: 1, activeAccountId: nil, accounts: [older, newer]))
        let double = RegistryDouble(.success(data))
        let factory = RecordingFactory()
        let manager = manager(double, factory: factory)
        manager.bootstrap()
        XCTAssertEqual(factory.made, [newer.id])
        XCTAssertEqual(manager.activeAccountId, newer.id)
        let saved = try JSONDecoder().decode(AccountRegistryState.self, from: try XCTUnwrap(double.written.last))
        XCTAssertEqual(saved.activeAccountId, newer.id)
    }

    func testRegistryWithDanglingActiveIdStartsTheMostRecentOne() throws {
        let only = CoreAccountFixtures.account(activeAt: 3)
        let data = try JSONEncoder().encode(AccountRegistryState(version: 1, activeAccountId: UUID(), accounts: [only]))
        let double = RegistryDouble(.success(data))
        let factory = RecordingFactory()
        let manager = manager(double, factory: factory)
        manager.bootstrap()
        XCTAssertEqual(factory.made, [only.id])
        XCTAssertEqual(manager.activeAccountId, only.id)
    }

    // MARK: Unreadable registry: no writes, and a way out

    private var ioError: NSError { NSError(domain: NSCocoaErrorDomain, code: NSFileReadUnknownError, userInfo: [NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(EIO))]) }

    private final class Clock: @unchecked Sendable { var date = Date(timeIntervalSince1970: 1000) }

    private func manager(_ double: RegistryDouble, factory: RecordingFactory, clock: Clock) -> AccountManager {
        AccountManager(registry: double.registry, factory: factory, environment: [:], accountDirectoryRemover: { _ in }, now: { clock.date })
    }

    /// The doc comment promises it; the add-account path used to write over an account list it never read.
    func testNothingIsPersistedWhileTheRegistryIsUnreadable() async {
        let double = RegistryDouble(.failure(noPermission))
        let factory = RecordingFactory()
        let manager = manager(double, factory: factory)
        manager.bootstrap()
        await manager.addAccount(useTestDc: false)
        XCTAssertTrue(double.written.isEmpty)
        XCTAssertTrue(factory.made.isEmpty)
        XCTAssertTrue(manager.accounts.isEmpty)
    }

    func testProtectionErrorsAreRecognised() {
        XCTAssertTrue(AccountRegistry.isProtectionError(noPermission))
        XCTAssertTrue(AccountRegistry.isProtectionError(NSError(domain: NSPOSIXErrorDomain, code: Int(EPERM))))
        XCTAssertTrue(AccountRegistry.isProtectionError(NSError(domain: NSCocoaErrorDomain, code: 1, userInfo: [NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES))])))
        XCTAssertFalse(AccountRegistry.isProtectionError(ioError))
    }

    func testProtectionLockNeverOffersStartOver() {
        let clock = Clock()
        let manager = manager(RegistryDouble(.failure(noPermission)), factory: RecordingFactory(), clock: clock)
        manager.bootstrap()
        clock.date.addTimeInterval(60)
        manager.ensureAccountExists()
        manager.ensureAccountExists()
        XCTAssertTrue(manager.registryUnavailable)
        XCTAssertFalse(manager.canStartOver)
        XCTAssertEqual(manager.lastError, "Couldn't read account list.")
    }

    func testPersistentIoErrorOffersStartOverOnlyAfterAWhile() {
        let clock = Clock()
        let manager = manager(RegistryDouble(.failure(ioError)), factory: RecordingFactory(), clock: clock)
        manager.bootstrap()
        manager.ensureAccountExists()
        XCTAssertFalse(manager.canStartOver, "two quick failures at launch are not persistent")
        clock.date.addTimeInterval(AccountManager.startOverAfterSeconds + 1)
        manager.ensureAccountExists()
        XCTAssertTrue(manager.canStartOver)
        XCTAssertEqual(manager.lastError, AccountManager.startOverMessage)
    }

    func testStartOverRebuildsFromTheDatabasesAndWritesTheRegistry() throws {
        let clock = Clock()
        let orphan = CoreAccountFixtures.account(activeAt: 5)
        let double = RegistryDouble(.failure(ioError))
        double.orphans = [orphan]
        let factory = RecordingFactory()
        let manager = manager(double, factory: factory, clock: clock)
        manager.bootstrap()
        clock.date.addTimeInterval(10)
        manager.ensureAccountExists()
        manager.startOver()
        XCTAssertFalse(manager.registryUnavailable)
        XCTAssertFalse(manager.canStartOver)
        XCTAssertEqual(factory.made, [orphan.id], "the database on disk is kept and used")
        let saved = try JSONDecoder().decode(AccountRegistryState.self, from: try XCTUnwrap(double.written.last))
        XCTAssertEqual(saved.accounts.map(\.id), [orphan.id])
    }

    func testStartOverKeepsACopyOfTheUnreadableRegistryFirst() {
        let clock = Clock()
        let double = RegistryDouble(.failure(ioError))
        let manager = manager(double, factory: RecordingFactory(), clock: clock)
        manager.bootstrap()
        clock.date.addTimeInterval(10)
        manager.ensureAccountExists()
        manager.startOver()
        XCTAssertEqual(double.copiesKept, 1)
        XCTAssertEqual(double.events.first, "copy", "the copy comes before the first write of the rebuilt registry")
        XCTAssertTrue(double.events.contains("write"))
    }

    func testOtherSignedInUserIdsLeavesOutTheClientItselfAndTestDcAccounts() throws {
        var a = CoreAccountFixtures.account(activeAt: 3)
        a.userId = 1
        var b = CoreAccountFixtures.account(activeAt: 2)
        b.userId = 2
        let test = Account(id: UUID(), useTestDc: true, displayName: nil, phoneNumber: nil, userId: 3, createdAt: Date(timeIntervalSince1970: 0), lastActiveAt: Date(timeIntervalSince1970: 1))
        let double = RegistryDouble(.success(try JSONEncoder().encode(AccountRegistryState(version: 1, activeAccountId: a.id, accounts: [a, b, test]))))
        let manager = manager(double, factory: RecordingFactory())
        manager.bootstrap()
        let client = try XCTUnwrap(manager.activeClient)
        XCTAssertEqual(manager.otherSignedInUserIds(besides: client), [2])
    }

    func testStartOverWithoutDatabasesCreatesOneAccountAndIsInertBeforeItIsOffered() {
        let clock = Clock()
        let double = RegistryDouble(.failure(ioError))
        let factory = RecordingFactory()
        let manager = manager(double, factory: factory, clock: clock)
        manager.bootstrap()
        manager.startOver()
        XCTAssertTrue(factory.made.isEmpty, "not offered yet: nothing happens")
        clock.date.addTimeInterval(10)
        manager.ensureAccountExists()
        manager.startOver()
        manager.startOver()
        XCTAssertEqual(factory.made.count, 1)
        XCTAssertEqual(manager.accounts.count, 1)
    }
}

/// The filesystem side of rebuilding a lost registry: which `tdlib/<uuid>` directories count as accounts.
final class CoreAccountRegistryOrphanTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("orphans-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    @discardableResult
    private func makeDirectory(_ name: String, files: [String: Int], modified: TimeInterval? = nil) throws -> URL {
        let dir = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for (file, size) in files {
            let url = dir.appendingPathComponent(file)
            try Data(count: size).write(to: url)
            if let modified {
                try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: modified)], ofItemAtPath: url.path)
            }
        }
        return dir
    }

    func testFindsOnlyUuidDirectoriesWithANonEmptyBinlog() throws {
        let good = UUID()
        try makeDirectory(good.uuidString, files: ["td.binlog": 10])
        try makeDirectory(UUID().uuidString, files: ["td.binlog": 0])
        try makeDirectory(UUID().uuidString, files: ["db.sqlite": 10])
        try makeDirectory(UUID().uuidString, files: ["td_test.binlog": 10])
        try makeDirectory("not-a-uuid", files: ["td.binlog": 10])
        try Data(count: 4).write(to: root.appendingPathComponent("accounts.json"))
        let found = AccountRegistry.orphanedAccountsOnDisk(in: root)
        XCTAssertEqual(found.map(\.id), [good])
        XCTAssertFalse(found.first?.useTestDc ?? true)
    }

    func testBinlogModificationTimeBecomesLastActive() throws {
        let a = UUID(), b = UUID()
        try makeDirectory(a.uuidString, files: ["td.binlog": 1], modified: 1_000)
        try makeDirectory(b.uuidString, files: ["td.binlog": 1], modified: 2_000)
        let found = AccountRegistry.orphanedAccountsOnDisk(in: root)
        let byId = Dictionary(uniqueKeysWithValues: found.map { ($0.id, $0.lastActiveAt) })
        XCTAssertEqual(byId[a], Date(timeIntervalSince1970: 1_000))
        XCTAssertEqual(byId[b], Date(timeIntervalSince1970: 2_000))
    }

    func testKeepCopyReplacesTheBackupOnlyWhenTheCopySucceeds() throws {
        let file = root.appendingPathComponent("accounts.json"), backup = root.appendingPathComponent("accounts.json.bak")
        try Data("old".utf8).write(to: backup)
        XCTAssertFalse(AccountRegistry.keepCopy(of: file, as: backup), "no source to copy")
        XCTAssertEqual(try Data(contentsOf: backup), Data("old".utf8), "the earlier backup survives a failed copy")
        try Data("new".utf8).write(to: file)
        XCTAssertTrue(AccountRegistry.keepCopy(of: file, as: backup))
        XCTAssertEqual(try Data(contentsOf: backup), Data("new".utf8))
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: root.path).filter { $0.hasSuffix(".tmp") }
        XCTAssertTrue(leftovers.isEmpty)
    }

    func testKeepCopyCreatesAMissingBackup() throws {
        let file = root.appendingPathComponent("accounts.json"), backup = root.appendingPathComponent("accounts.json.bak")
        try Data("x".utf8).write(to: file)
        XCTAssertTrue(AccountRegistry.keepCopy(of: file, as: backup))
        XCTAssertEqual(try Data(contentsOf: backup), Data("x".utf8))
    }

    func testMissingBaseDirectoryFindsNothing() {
        XCTAssertTrue(AccountRegistry.orphanedAccountsOnDisk(in: root.appendingPathComponent("nope")).isEmpty)
    }
}

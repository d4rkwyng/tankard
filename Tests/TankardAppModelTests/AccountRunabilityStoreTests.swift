import Foundation
import Testing
import TankardCore
@testable import TankardAppModel

@MainActor
struct AccountRunabilityStoreTests {
    func tree(_ prefix: PathAccess, cellar: PathAccess = .writable, caskroom: PathAccess = .writable,
              repository: PathAccess = .writable) -> HomebrewTreeAccess {
        HomebrewTreeAccess(prefix: prefix, cellar: cellar, caskroom: caskroom, repository: repository)
    }

    func result(user: MacUserKind, prefix: PathAccess, path: String = "/usr/local") -> AccountRunability {
        AccountRunability.classify(user: user, tree: tree(prefix), prefix: path)
    }

    func probe(_ canned: AccountRunability) -> AccountRunabilityProbe {
        AccountRunabilityProbe(
            userKind: { canned.user },
            pathAccess: { path in
                if path == canned.prefix { return canned.tree.prefix }
                if path.hasSuffix("/Cellar") { return canned.tree.cellar }
                if path.hasSuffix("/Caskroom") { return canned.tree.caskroom }
                if path.hasSuffix("/Homebrew") { return canned.tree.repository }
                return canned.tree.prefix
            },
            fileExists: { _ in false }
        )
    }

    func store(result canned: AccountRunability, brewMissing: Bool = false) -> (AppStore, CallLog) {
        let log = CallLog()
        let info = FakeInfoRunner(log: log, info: demoIntelInfo())
        let client = makeClient(info)
        var deps = AppStore.Dependencies(
            makeClient: {
                if brewMissing { throw BrewClientError.brewNotFound(searched: ["/nope"]) }
                return client
            },
            streamRunner: FakeStreamRunner(log: log) { _, _ in 0 },
            cache: nil, logURL: nil)
        deps.accountRunability = probe(canned)
        return (AppStore(deps: deps, settings: testSettings()), log)
    }

    @Test func administratorHasNoBannerAndCanMutate() async {
        let (store, _) = store(result: result(user: .administrator, prefix: .writable))
        await store.start()
        #expect(store.accountRunability?.mode == .full)
        #expect(store.accountRunabilityBanner == nil)
        #expect(!store.homebrewMutationsBlocked)
        #expect(!store.sudoOperationsBlocked)
        #expect(!store.windowBrewActionsBlocked)
    }

    @Test func administratorWithUnwritablePrefixIsNotAStandardUserFalsePositive() async {
        let (store, _) = store(result: result(user: .administrator, prefix: .notWritable))
        await store.start()
        #expect(store.accountRunability?.mode == .full)
        #expect(store.accountRunabilityBanner == nil)
        #expect(!store.homebrewMutationsBlocked)
    }

    @Test func standardUserWritablePrefixIsLimitedNoSudo() async {
        let canned = result(user: .standard, prefix: .writable, path: "/Users/pat/homebrew")
        let (store, _) = store(result: canned)
        await store.start()
        #expect(store.accountRunability?.mode == .limitedNoSudo)
        #expect(store.sudoOperationsBlocked)
        #expect(!store.homebrewMutationsBlocked)
        let banner = store.accountRunabilityBanner
        #expect(banner?.title == AccountRunabilityCopy.bannerTitle(canned))
        #expect(banner?.detail.contains("sudo") == true)
        store.dismissAccountRunabilityBanner()
        #expect(store.accountRunabilityBanner == nil)
    }

    @Test func standardUserUnwritablePrefixIsReadOnly() async {
        let canned = result(user: .standard, prefix: .notWritable)
        let (store, log) = store(result: canned)
        await store.start()
        #expect(store.accountRunability?.mode == .readOnly)
        #expect(store.homebrewMutationsBlocked)
        #expect(store.windowBrewActionsBlocked)
        #expect(store.accountRunabilityBanner?.title == AccountRunabilityCopy.bannerTitle(canned))
        #expect(store.report != nil)

        await store.refresh(manual: true)
        #expect(!log.calls.contains(["update"]))

        await store.startUpgrade()
        #expect(store.upgrade == nil)
        #expect(store.error?.title == AccountRunabilityCopy.mutationsBlockedTitle)
    }

    @Test func standardUserMissingPrefixIsBlocked() async {
        let canned = AccountRunability.classify(
            user: .standard,
            tree: tree(.missing, cellar: .missing, caskroom: .missing, repository: .missing),
            prefix: "/usr/local")
        let (store, _) = store(result: canned)
        await store.start()
        #expect(store.accountRunability?.mode == .blocked)
        #expect(store.homebrewMutationsBlocked)
        #expect(store.accountRunabilityBanner?.detail.contains("/usr/local") == true)
    }

    @Test func standardUserUnreadablePrefixIsBlocked() async {
        let canned = result(user: .standard, prefix: .unreadable)
        let (store, _) = store(result: canned)
        await store.start()
        #expect(store.accountRunability?.mode == .blocked)
        #expect(AccountRunabilityCopy.folderStatus(canned) == String(localized: "Homebrew folder cannot be read"))
    }

    @Test func missingBrewStillRecordsStandardUser() async {
        let canned = AccountRunability.classify(
            user: .standard,
            tree: HomebrewTreeAccess(prefix: .missing, cellar: .missing, caskroom: .missing, repository: .missing),
            prefix: "")
        let (store, _) = store(result: canned, brewMissing: true)
        await store.start()
        #expect(store.homebrewState.needsWelcome)
        #expect(store.accountRunability?.user == .standard)
        #expect(store.accountRunability?.mode == .blocked)
    }

    @Test func limitedAccountRefusesSudoCaskAndKeepsFormulaUpgrade() async throws {
        let canned = result(user: .standard, prefix: .writable)
        let (store, _) = store(result: canned)
        await store.start()
        var formula = try #require(store.packages.first { $0.kind == .formula && $0.upgradeAvailable })
        formula.upgradeAvailable = true
        var cask = Package.placeholder(kind: .cask, name: "windows-app")
        cask.installsPkg = true
        cask.upgradeAvailable = true

        await store.startUpgrade([cask])
        #expect(store.upgrade == nil)
        #expect(store.error?.title == AccountRunabilityCopy.sudoBlockedTitle)

        store.error = nil
        await store.startUpgrade([formula])
        #expect(store.upgrade != nil)
        #expect(store.error == nil)
    }

    @Test func copyNeverAsksAStandardUserToSetUpAskpass() {
        let note = AccountRunabilityCopy.onboardingPasswordNote
        #expect(!note.localizedCaseInsensitiveContains("askpass"))
        #expect(note.localizedCaseInsensitiveContains("administrator"))
        #expect(AccountRunabilityCopy.welcomeStandardUserNote.localizedCaseInsensitiveContains("administrator"))
    }

    @Test func noProbeLeavesExistingTestsUnchanged() async {
        let log = CallLog()
        let info = FakeInfoRunner(log: log, info: demoIntelInfo())
        let client = makeClient(info)
        let deps = AppStore.Dependencies(
            makeClient: { client },
            streamRunner: FakeStreamRunner(log: log) { _, _ in 0 },
            cache: nil, logURL: nil)
        let store = AppStore(deps: deps, settings: testSettings())
        await store.start()
        #expect(store.accountRunability == nil)
        #expect(store.accountRunabilityBanner == nil)
        #expect(!store.homebrewMutationsBlocked)
    }
}

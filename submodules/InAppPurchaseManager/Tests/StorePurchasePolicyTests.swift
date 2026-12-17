import XCTest
import InAppPurchaseManager

final class StorePurchasePolicyTests: XCTestCase {
    private let purchases: [StorePurchasePolicy.EntryPoint] = [
        .premiumSubscription, .premiumGiftPurchase, .premiumGiveawayPurchase, .starsTopUp,
        .starsGiftPurchase, .paidBoostPurchase, .tonTopUp, .storeKitProductRequests, .receiptRestore, .stakedDice, .premiumUpsellScreens, .botWidgets
    ]

    func testStoreBuildBlocksEveryPurchase() {
        let policy = StorePurchasePolicy(isStoreBuild: true)
        for entryPoint in self.purchases {
            XCTAssertFalse(policy.allows(entryPoint), "\(entryPoint)")
        }
        XCTAssertFalse(policy.sellsPremium)
        XCTAssertFalse(policy.sellsStars)
    }

    func testStoreBuildKeepsWhatTheUserAlreadyHas() {
        let policy = StorePurchasePolicy(isStoreBuild: true)
        for entryPoint in StorePurchasePolicy.EntryPoint.allCases where !self.purchases.contains(entryPoint) {
            XCTAssertTrue(policy.allows(entryPoint), "\(entryPoint)")
        }
    }

    func testNonStoreBuildAllowsEverything() {
        let policy = StorePurchasePolicy(isStoreBuild: false)
        for entryPoint in StorePurchasePolicy.EntryPoint.allCases {
            XCTAssertTrue(policy.allows(entryPoint), "\(entryPoint)")
        }
    }

    func testStoreBuildRunsNoBotWidgets() {
        XCTAssertFalse(StorePurchasePolicy(isStoreBuild: true).runsBotWidgets)
        XCTAssertFalse(StorePurchasePolicy(isStoreBuild: true).allows(.botWidgets))
        XCTAssertTrue(StorePurchasePolicy(isStoreBuild: false).runsBotWidgets)
    }

    func testDefaultBuildIsStoreBuild() {
        XCTAssertTrue(StorePurchasePolicy.current.isStoreBuild)
    }

    func testStoreBuildOffersNoDiceStake() {
        let store = StorePurchasePolicy(isStoreBuild: true)
        XCTAssertFalse(store.offersDiceStake(canSendMessages: true, emoji: "\u{1F3B2}", gameInfoAvailable: true))
        let other = StorePurchasePolicy(isStoreBuild: false)
        XCTAssertTrue(other.offersDiceStake(canSendMessages: true, emoji: "\u{1F3B2}", gameInfoAvailable: true))
        XCTAssertFalse(other.offersDiceStake(canSendMessages: false, emoji: "\u{1F3B2}", gameInfoAvailable: true))
        XCTAssertFalse(other.offersDiceStake(canSendMessages: true, emoji: "\u{1F3AF}", gameInfoAvailable: true))
        XCTAssertFalse(other.offersDiceStake(canSendMessages: true, emoji: "\u{1F3B2}", gameInfoAvailable: false))
    }

    func testStoreBuildReplacesPremiumPitchWithNeutralNote() {
        let store = StorePurchasePolicy(isStoreBuild: true)
        let note = store.premiumUpsellNote(isPremium: false, isOwnedGiftSource: false)
        XCTAssertEqual(note?.title, "Telegram Premium")
        XCTAssertEqual(note?.text, "This is a Telegram Premium feature.")
        XCTAssertEqual(note?.okTitle, "OK")
        XCTAssertNil(store.premiumUpsellNote(isPremium: true, isOwnedGiftSource: false))
        XCTAssertNil(store.premiumUpsellNote(isPremium: false, isOwnedGiftSource: true))
        XCTAssertNil(StorePurchasePolicy(isStoreBuild: false).premiumUpsellNote(isPremium: false, isOwnedGiftSource: false))
    }

    func testNeutralNoteHasNoSalesWording() {
        let words = ["buy", "subscribe", "get ", "price", "upgrade", "$"]
        let text = (PremiumUpsellNote.neutral.title + " " + PremiumUpsellNote.neutral.text).lowercased()
        for word in words {
            XCTAssertFalse(text.contains(word), word)
        }
    }
}

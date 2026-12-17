import Foundation

/// The one switch that keeps Telegram's own in-app products (Premium, Stars top-ups, Premium gifts and
/// giveaways, paid boosts) out of store builds. App Review 3.1.1 and the Play payments policy do not allow
/// a fork to sell them. A non-store build defines NANOGRAM_PURCHASES_ENABLED to turn them back on.
public struct StorePurchasePolicy: Equatable {
    public enum EntryPoint: CaseIterable {
        case premiumSubscription
        case premiumGiftPurchase
        case premiumGiveawayPurchase
        case starsTopUp
        case starsGiftPurchase
        case paidBoostPurchase
        case tonTopUp
        case storeKitProductRequests
        case receiptRestore
        // TON-staked dice (App Review 5.3/5.6: real-money gambling) and the Premium sales pitch screens.
        case stakedDice
        case premiumUpsellScreens
        // Bot widgets (HTML message widgets, code from the sender): off in a store build, with no switch to turn them on.
        case botWidgets

        // Never sold through Telegram's store products, so never blocked.
        case viewPremiumStatus
        case usePremiumFeatures
        case spendOwnedStars
        case receiveOrConvertGift
        case physicalGoodsPayment
        case redeemGiftCode
    }

    public static let current = StorePurchasePolicy(isStoreBuild: StorePurchasePolicy.buildIsStoreBuild)

    private static var buildIsStoreBuild: Bool {
        #if NANOGRAM_PURCHASES_ENABLED
        return false
        #else
        return true
        #endif
    }

    public let isStoreBuild: Bool

    public init(isStoreBuild: Bool) {
        self.isStoreBuild = isStoreBuild
    }

    public func allows(_ entryPoint: EntryPoint) -> Bool {
        switch entryPoint {
        case .premiumSubscription, .premiumGiftPurchase, .premiumGiveawayPurchase, .starsTopUp, .starsGiftPurchase, .paidBoostPurchase, .tonTopUp, .storeKitProductRequests, .receiptRestore, .stakedDice, .premiumUpsellScreens, .botWidgets:
            return !self.isStoreBuild
        case .viewPremiumStatus, .usePremiumFeatures, .spendOwnedStars, .receiveOrConvertGift, .physicalGoodsPayment, .redeemGiftCode:
            return true
        }
    }

    public var sellsPremium: Bool {
        return self.allows(.premiumSubscription)
    }

    /// Whether this build lets bot widgets run (and shows the Bot Widgets switch): non-store builds only.
    public var runsBotWidgets: Bool {
        return self.allows(.botWidgets)
    }

    public var sellsStars: Bool {
        return self.allows(.starsTopUp)
    }

    /// What the dice tooltip offers. The TON stake entry (value line, "Change" action and the stake amount that the
    /// "Send" action would carry) exists only for a sendable plain dice with server game info, and never in a store build.
    public func offersDiceStake(canSendMessages: Bool, emoji: String, gameInfoAvailable: Bool) -> Bool {
        return self.allows(.stakedDice) && canSendMessages && emoji == "\u{1F3B2}" && gameInfoAvailable
    }

    /// The neutral note that replaces a Premium pitch screen in a store build. nil means "show the real screen":
    /// non-store builds, users who already have Premium, and screens about something the user owns (a Premium gift).
    public func premiumUpsellNote(isPremium: Bool, isOwnedGiftSource: Bool) -> PremiumUpsellNote? {
        if self.allows(.premiumUpsellScreens) || isPremium || isOwnedGiftSource {
            return nil
        }
        return PremiumUpsellNote.neutral
    }
}

public struct PremiumUpsellNote: Equatable {
    public let title: String
    public let text: String
    public let okTitle: String

    public static let neutral = PremiumUpsellNote(title: "Telegram Premium", text: "This is a Telegram Premium feature.", okTitle: "OK")
}

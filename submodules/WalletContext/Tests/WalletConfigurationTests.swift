import XCTest
import TelegramCore
@testable import WalletContext

/// App Review 5.6: the iOS App Store build has no wallet, whatever the server's `wallet_available` says, so the server
/// cannot switch on a feature the reviewed binary never showed. A build that defines NANOGRAM_WALLET_ENABLED (and the Mac)
/// follows the server.
final class WalletConfigurationTests: XCTestCase {
    private func configuration(walletAvailable: Bool?) -> AppConfiguration {
        var configuration = AppConfiguration.defaultValue
        if let walletAvailable {
            configuration.data = JSON(dictionary: ["wallet_available": walletAvailable])
        }
        return configuration
    }

    func testTheStoreBuildHasNoWalletEvenWhenTheServerOffersIt() {
        #if NANOGRAM_WALLET_ENABLED
        XCTAssertTrue(WalletConfiguration.buildOffersWallet)
        #else
        XCTAssertFalse(WalletConfiguration.buildOffersWallet, "no iOS build defines NANOGRAM_WALLET_ENABLED")
        XCTAssertFalse(WalletConfiguration.with(appConfiguration: self.configuration(walletAvailable: true)).isAvailable)
        #endif
    }

    func testABuildThatOffersTheWalletFollowsTheServer() {
        XCTAssertTrue(WalletConfiguration.with(appConfiguration: self.configuration(walletAvailable: true), buildOffersWallet: true).isAvailable)
        XCTAssertFalse(WalletConfiguration.with(appConfiguration: self.configuration(walletAvailable: false), buildOffersWallet: true).isAvailable)
        XCTAssertFalse(WalletConfiguration.with(appConfiguration: self.configuration(walletAvailable: nil), buildOffersWallet: true).isAvailable)
    }

    func testABuildWithoutTheWalletIgnoresTheServer() {
        XCTAssertFalse(WalletConfiguration.with(appConfiguration: self.configuration(walletAvailable: true), buildOffersWallet: false).isAvailable)
    }

    /// Only availability is gated: the other wallet settings still come from the server.
    func testTheOtherSettingsStillFollowTheServer() {
        var configuration = AppConfiguration.defaultValue
        configuration.data = JSON(dictionary: ["wallet_available": true, "ton_blockchain_explorer_url": "https://tonviewer.com"])
        XCTAssertEqual(WalletConfiguration.with(appConfiguration: configuration, buildOffersWallet: false).explorerUrl, "https://tonviewer.com")
    }
}

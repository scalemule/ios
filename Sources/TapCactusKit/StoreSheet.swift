#if os(iOS) && !targetEnvironment(macCatalyst)
import StoreKit
import UIKit

/// Where on the screen an ad is, to open the App Store's sheet above it.
@MainActor final class Place {
    weak var view: UIView?
}

extension TapCactusAd.Store {
    /// What the App Store's sheet takes, so that Apple tells TapCactus when the app is then installed.
    @available(iOS 16.1, *)
    var parameters: [String: Any] {
        [
            SKStoreProductParameterITunesItemIdentifier: NSNumber(value: item),
            SKStoreProductParameterAdNetworkVersion: version,
            SKStoreProductParameterAdNetworkIdentifier: network,
            SKStoreProductParameterAdNetworkSourceIdentifier: NSNumber(value: source),
            SKStoreProductParameterAdNetworkSourceAppStoreIdentifier: NSNumber(value: from),
            SKStoreProductParameterAdNetworkNonce: nonce as NSUUID,
            SKStoreProductParameterAdNetworkTimestamp: NSNumber(value: at),
            SKStoreProductParameterAdNetworkAttributionSignature: signature,
        ]
    }
}

/// The App Store's own sheet for the app an ad is about.
@MainActor final class StoreSheet: NSObject, SKStoreProductViewControllerDelegate {
    /// Held while it is open: the sheet itself does not hold its delegate.
    private static var open: StoreSheet?
    private weak var sheet: UIViewController?

    /// Opens it above the ad. False when it cannot be opened here, and `failed` is called when it opened
    /// and could not show the app: the link of the ad then leads there.
    static func show(_ store: TapCactusAd.Store, above place: Place, failed: @escaping @MainActor () -> Void) -> Bool {
        guard #available(iOS 16.1, *), open?.sheet?.presentingViewController == nil, let top = place.view?.window?.rootViewController?.topmost else { return false }
        let sheet = SKStoreProductViewController()
        let keeper = StoreSheet()
        sheet.delegate = keeper
        keeper.sheet = sheet
        open = keeper
        sheet.loadProduct(withParameters: store.parameters) { [weak sheet] loaded, _ in
            Task { @MainActor in
                // Closed by the person before it answered: they did not ask for a browser.
                guard !loaded, open === keeper, let sheet else { return }
                open = nil
                sheet.dismiss(animated: true) { failed() }
            }
        }
        top.present(sheet, animated: true)
        return true
    }

    func productViewControllerDidFinish(_ sheet: SKStoreProductViewController) {
        Self.open = nil
        // iOS closes it by itself in newer versions; closing it again does nothing.
        sheet.dismiss(animated: true)
    }
}
#elseif canImport(UIKit) && !os(watchOS)
import UIKit

@MainActor final class Place {
    weak var view: UIView?
}

/// Only an iPhone or iPad has the sheet that Apple counts installs from.
@MainActor enum StoreSheet {
    static func show(_ store: TapCactusAd.Store, above place: Place, failed: @escaping @MainActor () -> Void) -> Bool { false }
}
#endif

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

/// What became of a tap on an ad for another app.
enum SheetAnswer { case opened, alreadyOpen, unavailable }

/// The App Store's own sheet for the app an ad is about.
@MainActor final class StoreSheet: NSObject, SKStoreProductViewControllerDelegate {
    /// Held while each is open, one to a window: a sheet does not hold its delegate.
    private static var open: [StoreSheet] = []
    private weak var sheet: UIViewController?
    private weak var window: UIWindow?
    private let failed: @MainActor () -> Void
    private var appeared = false
    private var unloaded = false

    private init(failed: @escaping @MainActor () -> Void) { self.failed = failed }

    /// Opens it above the ad. `failed` is called when it opened and could not show the app: the link of the ad
    /// then leads there. Not when the person closed it first: they did not ask for a browser.
    static func show(_ store: TapCactusAd.Store, above place: Place, failed: @escaping @MainActor () -> Void) -> SheetAnswer {
        guard #available(iOS 16.1, *) else { return .unavailable }
        guard let window = place.view?.window, let top = window.rootViewController?.topmost else { return .unavailable }
        open.removeAll { $0.sheet?.presentingViewController == nil }
        // A second tap, while the first one's sheet is on its way.
        if open.contains(where: { $0.window === window }) { return .alreadyOpen }
        let sheet = SKStoreProductViewController()
        let keeper = StoreSheet(failed: failed)
        sheet.delegate = keeper
        keeper.sheet = sheet
        keeper.window = window
        top.present(sheet, animated: true) { keeper.appeared = true; keeper.giveUpIfItMust() }
        // The system refuses at times, as in the middle of another change of screens.
        guard sheet.presentingViewController != nil else { return .unavailable }
        open.append(keeper)
        sheet.loadProduct(withParameters: store.parameters) { loaded, _ in
            Task { @MainActor in
                keeper.unloaded = !loaded
                keeper.giveUpIfItMust()
            }
        }
        return .opened
    }

    /// Closes a sheet that could not show the app, once it is fully open: one that is still opening may not close.
    private func giveUpIfItMust() {
        guard unloaded, appeared, let sheet, let below = sheet.presentingViewController else { return }
        if sheet.isBeingDismissed {
            // The person is swiping it away. If they let it spring back, it is closed for them.
            sheet.transitionCoordinator?.animate(alongsideTransition: nil) { [weak self] swipe in
                if swipe.isCancelled { self?.giveUpIfItMust() }
            }
            return
        }
        unloaded = false
        // From below, so that whatever the App Store put on top of the sheet closes with it.
        below.dismiss(animated: true) { [self] in
            Self.open.removeAll { $0 === self }
            failed()
        }
    }

    nonisolated func productViewControllerDidFinish(_: SKStoreProductViewController) {
        // The system calls it on the main thread.
        MainActor.assumeIsolated {
            Self.open.removeAll { $0 === self }
            // iOS closes it by itself in newer versions; closing it again does nothing.
            if let sheet, sheet.presentingViewController != nil, !sheet.isBeingDismissed { sheet.dismiss(animated: true) }
        }
    }
}
#elseif canImport(UIKit) && !os(watchOS)
import UIKit

@MainActor final class Place {
    weak var view: UIView?
}

enum SheetAnswer { case opened, alreadyOpen, unavailable }

/// Only an iPhone or iPad has the sheet that Apple counts installs from.
@MainActor enum StoreSheet {
    static func show(_ store: TapCactusAd.Store, above place: Place, failed: @escaping @MainActor () -> Void) -> SheetAnswer { .unavailable }
}
#endif

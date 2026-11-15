//
//  DeeplinkManager.swift
//  Rippple
//
//  Created by Kevin Cador on 29/01/2018.
//  Copyright © Trakt. All rights reserved.
//

import UIKit

/// A screen that can show some deeplinks itself, so they don't open in a new modal.
protocol DeeplinkResponder: AnyObject {
    /// Shows the deeplink in the window and returns true, or returns false to leave it to the next responder.
    func handle(deeplink: DeeplinkType, in window: UIWindow) -> Bool
}

final class DeeplinkManager {
    static let shared = DeeplinkManager()
    private init() {}

    private struct WeakDeeplinkResponder {
        weak var responder: DeeplinkResponder?
    }

    private var responders = [WeakDeeplinkResponder]()

    private var deeplinkType: DeeplinkType?

    private var isProcessingDeeplink = false

    @discardableResult
    func registerDeeplink(url: URL) -> Bool {
        let deeplinkType = DeeplinkParser.shared.parseDeepLink(url)
        if deeplinkType != self.deeplinkType {
            self.deeplinkType = deeplinkType
        }
        if self.deeplinkType != nil {
            isProcessingDeeplink = false
            return true
        } else {
            return false
        }
    }

    func shouldOpenDeeplink() -> Bool {
        if AppManager.shared.mainAppIsDisplayed == false { return false }
        if isProcessingDeeplink == true { return false }
        if deeplinkType != nil {
            isProcessingDeeplink = true
            return true
        } else {
            return false
        }
    }

    func handleDeeplink() -> DeeplinkType? {
        guard let deeplink = deeplinkType else { return nil }

        deeplinkType = nil
        isProcessingDeeplink = false

        return deeplink
    }

    func register(responder: DeeplinkResponder) {
        responders.removeAll { $0.responder == nil || $0.responder === responder }
        responders.append(WeakDeeplinkResponder(responder: responder))
    }

    /// Offers the pending deeplink to the registered responders, most recent first. Returns false when none took it.
    func handleDeeplinkWithResponders(in window: UIWindow) -> Bool {
        guard let deeplink = deeplinkType else { return false }

        for responder in responders.reversed().compactMap(\.responder) where responder.handle(deeplink: deeplink, in: window) {
            deeplinkType = nil
            isProcessingDeeplink = false
            return true
        }
        return false
    }

    func openInApp(_ url: URL) -> Bool {
        guard SessionManager.shared.isLoggedIn,
              DeeplinkParser.shared.isSupportedWebLink(url),
              registerDeeplink(url: url) else { return false }
        if shouldOpenDeeplink() {
            UIApplication.shared.switchToDeeplink()
        }
        return true
    }
}

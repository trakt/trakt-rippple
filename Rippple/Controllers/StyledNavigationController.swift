//
//  StyledNavigationController.swift
//  Rippple
//
//  Created by Kevin Cador on 22/12/2017.
//  Copyright © Trakt. All rights reserved.
//

import UIKit

class StyledNavigationController: UINavigationController {}

class DeeplinkNavigationController: StyledNavigationController {
    var deeplink: DeeplinkType?

    override func viewDidLoad() {
        super.viewDidLoad()

        DeeplinkManager.shared.register(responder: self)
    }
}

extension DeeplinkNavigationController: DeeplinkResponder {
    /// The same deeplink opened again reuses this modal while it is on top, instead of stacking another one.
    func handle(deeplink: DeeplinkType, in window: UIWindow) -> Bool {
        guard viewIfLoaded?.window == window, presentedViewController == nil, !isBeingDismissed else { return false }

        if let toWatchViewController = viewControllers.first as? ToWatchViewController {
            guard toWatchViewController.open(deeplink: deeplink) else { return false }
        } else if let searchViewController = viewControllers.first as? SearchViewController, case .search(let query) = deeplink {
            searchViewController.searchController.searchBar.text = query ?? ""
            searchViewController.updateSearchResults(for: searchViewController.searchController)
        } else if deeplink != self.deeplink {
            return false
        }

        popToRootViewController(animated: true)
        return true
    }
}

class WatchingNavigationController: StyledNavigationController {}

class EpisodeWatchingNavigationController: StyledNavigationController {}

class SearchNavigationController: StyledNavigationController {}

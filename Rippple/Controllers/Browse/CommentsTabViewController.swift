//
//  CommentsTabViewController.swift
//  Rippple
//
//  Created by Kevin Cador on 25/04/2026.
//  Copyright © Trakt. All rights reserved.
//

import UIKit

final class CommentsTabViewController: UIViewController {
    private enum FeedType: Int {
        case all
        case trending
        case forYou
    }

    private enum Filter: Int {
        case all
        case becauseYouWatchedOnly
        case becauseYouFollowOnly
    }

    private let orderBarButtonItem = UIBarButtonItem(image: UIImage(systemName: "line.horizontal.3.decrease"),
                                                     style: .plain,
                                                     target: nil,
                                                     action: nil)
    private let filterBarButtonItem = UIBarButtonItem(image: UIImage(systemName: "ellipsis"),
                                                      style: .plain,
                                                      target: nil,
                                                      action: nil)

    private var commentsViewController: CommentsViewController?

    private var feedType = FeedType(rawValue: UserDefaults.standard.integer(forKey: "CommentsTabViewController.currentSorting")) ?? .all {
        didSet {
            UserDefaults.standard.set(feedType.rawValue, forKey: "CommentsTabViewController.currentSorting")
            UserDefaults.standard.synchronize()
            applyFeedType(reset: true)
        }
    }

    private var currentFilter = Filter(rawValue: UserDefaults.standard.integer(forKey: "ForYouViewController.currentFilter")) ?? .all {
        didSet {
            UserDefaults.standard.set(currentFilter.rawValue, forKey: "ForYouViewController.currentFilter")
            UserDefaults.standard.synchronize()
            applyFilter()
        }
    }

    private var currentMediaType = CommentMediaType(rawValue: UserDefaults.standard.string(forKey: "CommentsTabViewController.currentMediaType") ?? "") ?? .all {
        didSet {
            UserDefaults.standard.set(currentMediaType.rawValue, forKey: "CommentsTabViewController.currentMediaType")
            UserDefaults.standard.synchronize()
            applyFeedType(reset: true)
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        navigationItem.style = .browser
        view.backgroundColor = .ripppleViewBackground

        configureProfileBarButtonItem()
        configureBarButtonItems()
        embedCommentsViewController()
        applyFeedType(reset: false)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)

        navigationItem.style = .browser
    }

    private func embedCommentsViewController() {
        let commentsViewController = UIStoryboard(name: "Main", bundle: nil).instantiateViewController(identifier: "CommentsViewController") as! CommentsViewController
        commentsViewController.coordinator = CommentsCoordinator(type: .feed)
        self.commentsViewController = commentsViewController

        addChild(commentsViewController)
        commentsViewController.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(commentsViewController.view)
        NSLayoutConstraint.activate([
            commentsViewController.view.topAnchor.constraint(equalTo: view.topAnchor),
            commentsViewController.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            commentsViewController.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            commentsViewController.view.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])
        commentsViewController.didMove(toParent: self)
        // The navigation bar follows this controller's navigationItem, so the embedded
        // table view must be registered here or the bar may stay transparent while scrolling.
        setContentScrollView(commentsViewController.tableView, for: .top)
    }

    private func configureProfileBarButtonItem() {
        #if targetEnvironment(macCatalyst)
        navigationItem.leftBarButtonItem = nil
        #else
        if UIDevice.current.userInterfaceIdiom == .pad {
            navigationItem.leftBarButtonItem = nil
            return
        }

        let profileButton = ProfileButton()
        let profileAction = UIAction(handler: { [weak self] _ in
            guard let self = self else { return }
            let profileViewController = UIStoryboard(name: "Profile", bundle: nil).instantiateInitialViewController()!
            self.present(profileViewController, animated: true)
            UISelectionFeedbackGenerator().selectionChanged()
        })
        profileButton.addAction(profileAction, for: .touchUpInside)
        navigationItem.leftBarButtonItem = UIBarButtonItem(customView: profileButton)
        #endif
    }

    private func configureBarButtonItems() {
        orderBarButtonItem.accessibilityLabel = String(localized: "Filter Comments")
        orderBarButtonItem.accessibilityHint = String(localized: "Choose a feed and media type")
        orderBarButtonItem.primaryAction = nil
        orderBarButtonItem.menu = orderMenu()
        filterBarButtonItem.accessibilityLabel = String(localized: "Filter For You Comments")
        filterBarButtonItem.primaryAction = nil
        filterBarButtonItem.menu = forYouFilterMenu()
        updateRightBarButtonItems(animated: false)
    }

    private func applyFeedType(reset: Bool) {
        switch feedType {
        case .all:
            commentsViewController?.coordinator = CommentsCoordinator(type: .feed, mediaType: currentMediaType)
        case .trending:
            commentsViewController?.coordinator = CommentsCoordinator(type: .trending, mediaType: currentMediaType)
        case .forYou:
            commentsViewController?.coordinator = CommentsCoordinator(type: .forYou,
                                                                      mediaType: currentMediaType,
                                                                      forYouFilter: forYouFilter)
            applyFilter()
        }

        updateNavigationTitle()
        orderBarButtonItem.menu = orderMenu()
        filterBarButtonItem.menu = forYouFilterMenu()
        updateRightBarButtonItems(animated: reset)

        if reset {
            commentsViewController?.coordinator.reset()
        }
    }

    private func applyFilter() {
        updateNavigationTitle()
        filterBarButtonItem.menu = forYouFilterMenu()
    }

    private func applyForYouFilter(_ filter: Filter) {
        let shouldReset = feedType == .forYou
        currentFilter = filter
        if shouldReset {
            applyFeedType(reset: true)
        } else {
            feedType = .forYou
        }
    }

    private var forYouFilter: ForYouManager.Filter {
        switch currentFilter {
        case .all:
            return .all
        case .becauseYouWatchedOnly:
            return .becauseYouWatchedOnly
        case .becauseYouFollowOnly:
            return .becauseYouFollowOnly
        }
    }

    private func updateNavigationTitle() {
        navigationItem.title = String(localized: "Comments")

        let feedSubtitle: String
        switch feedType {
        case .all:
            feedSubtitle = String(localized: "Latest")
        case .trending:
            feedSubtitle = String(localized: "Trending")
        case .forYou:
            switch currentFilter {
            case .all:
                feedSubtitle = String(localized: "For You")
            case .becauseYouWatchedOnly:
                feedSubtitle = String(localized: "Because You Watched")
            case .becauseYouFollowOnly:
                feedSubtitle = String(localized: "Because You Follow")
            }
        }

        switch currentMediaType {
        case .all:
            navigationItem.subtitle = feedSubtitle
        case .movies:
            navigationItem.subtitle = String(format: NSLocalizedString("%@ · Movies", comment: ""), "\(feedSubtitle)")
        case .shows:
            navigationItem.subtitle = String(format: NSLocalizedString("%@ · Shows", comment: ""), "\(feedSubtitle)")
        case .seasons:
            navigationItem.subtitle = String(format: NSLocalizedString("%@ · Seasons", comment: ""), "\(feedSubtitle)")
        case .episodes:
            navigationItem.subtitle = String(format: NSLocalizedString("%@ · Episodes", comment: ""), "\(feedSubtitle)")
        }
    }

    private func updateRightBarButtonItems(animated: Bool) {
        if feedType == .forYou {
            navigationItem.setRightBarButtonItems([filterBarButtonItem, .fixedSpace(), orderBarButtonItem],
                                                  animated: animated)
        } else {
            navigationItem.setRightBarButtonItems([orderBarButtonItem], animated: animated)
        }
    }

    private func orderMenu() -> UIMenu {
        let latest = UIAction(title: String(localized: "Latest"),
                              state: feedType == .all ? .on : .off) { [weak self] _ in
            guard let self = self else { return }
            self.feedType = .all
        }

        let trending = UIAction(title: String(localized: "Trending"),
                                state: feedType == .trending ? .on : .off) { [weak self] _ in
            guard let self = self else { return }
            self.feedType = .trending
        }

        let forYou = UIAction(title: String(localized: "For You"),
                              state: feedType == .forYou ? .on : .off) { [weak self] _ in
            guard let self = self else { return }
            self.feedType = .forYou
        }

        let feeds = UIMenu(options: .displayInline, children: [latest, trending, forYou])

        return UIMenu(children: [feeds, mediaTypeMenu()])
    }

    private func mediaTypeMenu() -> UIMenu {
        let all = UIAction(title: String(localized: "Everything"),
                           state: currentMediaType == .all ? .on : .off) { [weak self] _ in
            guard let self = self else { return }
            self.currentMediaType = .all
        }

        let movies = UIAction(title: String(localized: "Movies"),
                              state: currentMediaType == .movies ? .on : .off) { [weak self] _ in
            guard let self = self else { return }
            self.currentMediaType = .movies
        }

        let shows = UIAction(title: String(localized: "Shows"),
                             state: currentMediaType == .shows ? .on : .off) { [weak self] _ in
            guard let self = self else { return }
            self.currentMediaType = .shows
        }

        let seasons = UIAction(title: String(localized: "Seasons"),
                               state: currentMediaType == .seasons ? .on : .off) { [weak self] _ in
            guard let self = self else { return }
            self.currentMediaType = .seasons
        }

        let episodes = UIAction(title: String(localized: "Episodes"),
                                state: currentMediaType == .episodes ? .on : .off) { [weak self] _ in
            guard let self = self else { return }
            self.currentMediaType = .episodes
        }

        return UIMenu(title: String(localized: "What do you want to see?"),
                      options: .displayInline,
                      children: [all, movies, shows, seasons, episodes])
    }

    private func forYouFilterMenu() -> UIMenu {
        let all = UIAction(title: String(localized: "For You"),
                           state: currentFilter == .all ? .on : .off) { [weak self] _ in
            guard let self = self else { return }
            self.applyForYouFilter(.all)
        }

        let watched = UIAction(title: String(localized: "Because You Watched"),
                               state: currentFilter == .becauseYouWatchedOnly ? .on : .off) { [weak self] _ in
            guard let self = self else { return }
            self.applyForYouFilter(.becauseYouWatchedOnly)
        }

        let follow = UIAction(title: String(localized: "Because You Follow"),
                              state: currentFilter == .becauseYouFollowOnly ? .on : .off) { [weak self] _ in
            guard let self = self else { return }
            self.applyForYouFilter(.becauseYouFollowOnly)
        }

        return UIMenu(title: String(localized: "What do you want to see?"), children: [all, watched, follow])
    }
}

//
//  DeeplinkLoadingViewController.swift
//  Rippple
//
//  Created by Kevin Cador on 29/01/2018.
//  Copyright © Trakt. All rights reserved.
//

import Moya
import UIKit

final class DeeplinkLoadingViewController: UIViewController, UINavigationControllerDelegate {
    enum DeeplinkError: Error {
        case parsingError(error: Error)
        case fetchingError(error: Error)
        case unsupportedLinkError
        case deeplinkNotFoundError
    }

    @IBOutlet var loadingLabel: UILabel!

    private var migrationLoadingTimer: Timer?

    private var migrationLoadingMessages = [
        String(localized: "Snapping data into place..."),
        String(localized: "Crossing multiverses..."),
        String(localized: "Entering the next phase..."),
        String(localized: "Loading the sequel..."),
        String(localized: "Rewriting the canon..."),
        String(localized: "Refactoring reality..."),
        String(localized: "Balancing the Force..."),
        String(localized: "Consulting the Jedi Council..."),
        String(localized: "Adjusting the Matrix..."),
        String(localized: "Following the white rabbit..."),
        String(localized: "Executing Order 66... just kidding."),
        String(localized: "No data was harmed..."),
        String(localized: "Restoring the Sacred Timeline...")
    ]

    private var migrationLoadingMessageQueue: [String] = []

    override func prepare(for segue: UIStoryboardSegue, sender: Any?) {
        if let commentsViewController = segue.destination as? CommentsViewController {
            let type = sender as! CommentsCoordinator.ListType
            commentsViewController.coordinator = CommentsCoordinator(type: type)
        }

        if let mediaViewController = segue.destination as? MediaViewController {
            let media = sender as! MediaModel
            mediaViewController.media = media
            mediaViewController.isDeeplink = true
        }

        if let seasonsViewController = segue.destination as? SeasonsViewController {
            let media = sender as! MediaModel
            seasonsViewController.show = media.show!
            seasonsViewController.season = media.season
        }

        if let browseViewController = segue.destination as? BrowseViewController,
           segue.identifier == "browse this week" {
            browseViewController.model = BrowseConfigManager.shared.newAndHot
        }

        if let searchViewController = segue.destination as? SearchViewController,
           let query = sender as? String {
            searchViewController.searchQuery = query
            searchViewController.isDeeplink = true
        }

        if let toWatchViewController = segue.destination as? ToWatchViewController {
            _ = toWatchViewController.view
            switch segue.identifier {
            case "toWatchMovies":
                toWatchViewController.currentType = .movies
            case "toWatchEpisodes":
                toWatchViewController.currentType = .episodes
            default:
                break
            }
        }
    }

    @IBSegueAction
    func makePeopleViewController(coder: NSCoder, sender: Any?) -> PeopleViewController? {
        PeopleViewController(coder: coder,
                             cast: sender as? Cast ?? nil,
                             job: sender as? Job ?? nil,
                             person: sender as? Person ?? nil)
    }

    @IBSegueAction
    func makeListViewController(coder: NSCoder, sender: Any?) -> ListViewController? {
        guard let list = sender as? List else { return nil }
        return ListViewController(coder: coder,
                                  list: list,
                                  user: list.user)
    }

    override func viewIsAppearing(_ animated: Bool) {
        super.viewIsAppearing(animated)

        navigationController?.delegate = self

        guard let deeplink = DeeplinkManager.shared.handleDeeplink() else {
            backToMainApp(withError: .deeplinkNotFoundError)
            return
        }

        (navigationController as? DeeplinkNavigationController)?.deeplink = deeplink

        process(deeplink: deeplink)
    }

    private func process(deeplink: DeeplinkType) {
        switch deeplink {
        case .show(let id):
            loadingLabel.text = String(localized: "Looking for show...")
            TraktAPIProvider.provider.request(TraktAPIService.show(id: id, extended: .full),
                                              callbackQueue: DispatchQueue.global(qos: .userInitiated)) { [weak self] result in
                guard let self = self else { return }
                switch result {
                case .success(let moyaResponse):
                    do {
                        let response = try moyaResponse.filterSuccessfulStatusCodes()

                        let show = try response.map(Show.self, using: TraktAPIProvider.decoder)

                        DispatchQueue.main.async {
                            self.performSegue(withIdentifier: "media", sender: show.mediaModel)
                        }
                    } catch {
                        DispatchQueue.main.async {
                            self.backToMainApp(withError: .parsingError(error: error))
                        }
                    }
                case .failure(let error):
                    DispatchQueue.main.async {
                        self.backToMainApp(withError: .fetchingError(error: error))
                    }
                }
            }
            return
        case .season(let showId, let seasonNumber):
            loadingLabel.text = String(localized: "Looking for season...")
            TraktAPIProvider.provider.request(TraktAPIService.show(id: showId, extended: .full),
                                              callbackQueue: DispatchQueue.global(qos: .userInitiated)) { [weak self] result in
                guard let self = self else { return }
                switch result {
                case .success(let moyaResponse):
                    do {
                        let response = try moyaResponse.filterSuccessfulStatusCodes()

                        let show = try response.map(Show.self, using: TraktAPIProvider.decoder)

                        TraktAPIProvider.provider.request(TraktAPIService.seasons(id: show.identifiers.trakt!),
                                                          callbackQueue: DispatchQueue.global(qos: .userInitiated)) { [weak self] result in
                            guard let self = self else { return }
                            switch result {
                            case .success(let moyaResponse):
                                do {
                                    let response = try moyaResponse.filterSuccessfulStatusCodes()

                                    let seasons = try response.map([Season].self, using: TraktAPIProvider.decoder)

                                    for season in seasons where season.number == seasonNumber {
                                        DispatchQueue.main.async {
                                            self.performSegue(withIdentifier: "media",
                                                              sender: season.mediaModel(given: show))
                                        }
                                        return
                                    }

                                    DispatchQueue.main.async {
                                        if let season = seasons.first {
                                            self.performSegue(withIdentifier: "media",
                                                              sender: season.mediaModel(given: show))
                                        } else {
                                            self.performSegue(withIdentifier: "media",
                                                              sender: show.mediaModel)
                                        }
                                    }
                                } catch {
                                    DispatchQueue.main.async {
                                        self.backToMainApp(withError: .parsingError(error: error))
                                    }
                                }
                            case .failure(let error):
                                DispatchQueue.main.async {
                                    self.backToMainApp(withError: .fetchingError(error: error))
                                }
                            }
                        }
                    } catch {
                        DispatchQueue.main.async {
                            self.backToMainApp(withError: .parsingError(error: error))
                        }
                    }
                case .failure(let error):
                    DispatchQueue.main.async {
                        self.backToMainApp(withError: .fetchingError(error: error))
                    }
                }
            }
            return
        case .episode(let showId, let season, let episode):
            loadingLabel.text = String(localized: "Looking for episode...")
            TraktAPIProvider.provider.request(TraktAPIService.show(id: showId, extended: .full),
                                              callbackQueue: DispatchQueue.global(qos: .userInitiated)) { [weak self] result in
                guard let self = self else { return }
                switch result {
                case .success(let moyaResponse):
                    do {
                        let response = try moyaResponse.filterSuccessfulStatusCodes()

                        let show = try response.map(Show.self, using: TraktAPIProvider.decoder)

                        TraktAPIProvider.provider.request(TraktAPIService.episode(id: showId, season: season, episode: episode),
                                                          callbackQueue: DispatchQueue.global(qos: .userInitiated)) { [weak self] result in
                            guard let self = self else { return }
                            switch result {
                            case .success(let moyaResponse):
                                do {
                                    let response = try moyaResponse.filterSuccessfulStatusCodes()

                                    let episode = try response.map(Episode.self, using: TraktAPIProvider.decoder)

                                    DispatchQueue.main.async {
                                        self.performSegue(withIdentifier: "media",
                                                          sender: episode.mediaModel(given: show))
                                    }
                                } catch {
                                    DispatchQueue.main.async {
                                        self.backToMainApp(withError: .parsingError(error: error))
                                    }
                                }
                            case .failure(let error):
                                DispatchQueue.main.async {
                                    self.backToMainApp(withError: .fetchingError(error: error))
                                }
                            }
                        }
                    } catch {
                        DispatchQueue.main.async {
                            self.backToMainApp(withError: .parsingError(error: error))
                        }
                    }
                case .failure(let error):
                    DispatchQueue.main.async {
                        self.backToMainApp(withError: .fetchingError(error: error))
                    }
                }
            }
            return
        case .movie(let id):
            loadingLabel.text = String(localized: "Looking for movie...")
            TraktAPIProvider.provider.request(TraktAPIService.movie(id: id, extended: .full),
                                              callbackQueue: DispatchQueue.global(qos: .userInitiated)) { [weak self] result in
                guard let self = self else { return }
                switch result {
                case .success(let moyaResponse):
                    do {
                        let response = try moyaResponse.filterSuccessfulStatusCodes()

                        let movie = try response.map(Movie.self, using: TraktAPIProvider.decoder)

                        DispatchQueue.main.async {
                            self.performSegue(withIdentifier: "media",
                                              sender: movie.mediaModel)
                        }
                    } catch {
                        DispatchQueue.main.async {
                            self.backToMainApp(withError: .parsingError(error: error))
                        }
                    }
                case .failure(let error):
                    DispatchQueue.main.async {
                        self.backToMainApp(withError: .fetchingError(error: error))
                    }
                }
            }
            return
        case .comment(let id):
            openComment(with: id)
            return
        case .user(let id):
            loadingLabel.text = String(localized: "Looking for user...")
            TraktAPIProvider.fetchUser(with: id,
                                       callbackQueue: DispatchQueue.global(qos: .userInitiated)) { [weak self] result in
                guard let self = self else { return }
                switch result {
                case .success(let moyaResponse):
                    do {
                        let response = try moyaResponse.filterSuccessfulStatusCodes()

                        let user = try response.map(User.self, using: TraktAPIProvider.decoder)

                        DispatchQueue.main.async {
                            if user.isCurrentUser {
                                let profileViewController = UIStoryboard(name: "Profile", bundle: nil).instantiateViewController(identifier: "ProfileViewController")
                                self.navigationController?.pushViewController(profileViewController, animated: true)
                            } else {
                                self.performSegue(withIdentifier: "deeplink",
                                                  sender: CommentsCoordinator.ListType.user(user))
                            }
                        }
                    } catch {
                        DispatchQueue.main.async {
                            self.backToMainApp(withError: .parsingError(error: error))
                        }
                    }
                case .failure(let error):
                    DispatchQueue.main.async {
                        self.backToMainApp(withError: .fetchingError(error: error))
                    }
                }
            }
            return
        case .people(let slug):
            loadingLabel.text = String(localized: "Looking for people...")
            TraktAPIProvider.provider.request(TraktAPIService.peopleSlug(slug: slug),
                                              callbackQueue: DispatchQueue.global(qos: .userInitiated)) { [weak self] result in
                guard let self = self else { return }
                switch result {
                case .success(let moyaResponse):
                    do {
                        let response = try moyaResponse.filterSuccessfulStatusCodes()

                        let person = try response.map(Person.self, using: TraktAPIProvider.decoder)

                        DispatchQueue.main.async {
                            self.performSegue(withIdentifier: "people",
                                              sender: person)
                        }
                    } catch {
                        DispatchQueue.main.async {
                            self.backToMainApp(withError: .parsingError(error: error))
                        }
                    }
                case .failure(let error):
                    DispatchQueue.main.async {
                        self.backToMainApp(withError: .fetchingError(error: error))
                    }
                }
            }
            return
        case .notificationsSettings:
            performSegue(withIdentifier: "notifications", sender: nil)
        case .whereToWatchSettings:
            performSegue(withIdentifier: "wheretowatch", sender: nil)
        case .appIconSettings:
            performSegue(withIdentifier: "appicon", sender: nil)
        case .whatsNew:
            performSegue(withIdentifier: "what's new", sender: nil)
        case .tmdbShow(let tmdbShowId):
            loadingLabel.text = String(localized: "Looking for show...")
            TraktAPIProvider.provider.request(.lookup(tmdbID: tmdbShowId, type: .show),
                                              callbackQueue: DispatchQueue.global(qos: .userInitiated)) { [weak self] result in
                guard let self = self else { return }
                switch result {
                case .success(let moyaResponse):
                    do {
                        let response = try moyaResponse.filterSuccessfulStatusCodes()

                        guard let show = try response.map([MediaItem].self, using: TraktAPIProvider.decoder).first(where: { $0.show != nil })?.show else {
                            DispatchQueue.main.async {
                                self.backToMainApp(withError: DeeplinkError.deeplinkNotFoundError)
                            }
                            return
                        }

                        DispatchQueue.main.async {
                            self.performSegue(withIdentifier: "media", sender: show.mediaModel)
                        }
                    } catch {
                        DispatchQueue.main.async {
                            self.backToMainApp(withError: .parsingError(error: error))
                        }
                    }
                case .failure(let error):
                    DispatchQueue.main.async {
                        self.backToMainApp(withError: .fetchingError(error: error))
                    }
                }
            }
            return
        case .tmdbSeason(let tmdbShowId, let season):
            loadingLabel.text = String(localized: "Looking for season...")
            TraktAPIProvider.provider.request(.lookup(tmdbID: tmdbShowId, type: .show),
                                              callbackQueue: DispatchQueue.global(qos: .userInitiated)) { [weak self] result in
                guard let self = self else { return }
                switch result {
                case .success(let moyaResponse):
                    do {
                        let response = try moyaResponse.filterSuccessfulStatusCodes()

                        guard let show = try response.map([MediaItem].self, using: TraktAPIProvider.decoder).first(where: { $0.show != nil })?.show else {
                            DispatchQueue.main.async {
                                self.backToMainApp(withError: DeeplinkError.deeplinkNotFoundError)
                            }
                            return
                        }

                        DispatchQueue.main.async {
                            self.process(deeplink: DeeplinkType.season(showId: "\(show.identifiers.trakt!)", season: season))
                        }
                    } catch {
                        DispatchQueue.main.async {
                            self.backToMainApp(withError: .parsingError(error: error))
                        }
                    }
                case .failure(let error):
                    DispatchQueue.main.async {
                        self.backToMainApp(withError: .fetchingError(error: error))
                    }
                }
            }
            return
        case .tmdbEpisode(let tmdbShowId, let season, let episode):
            loadingLabel.text = String(localized: "Looking for episode...")
            TraktAPIProvider.provider.request(.lookup(tmdbID: tmdbShowId, type: .show),
                                              callbackQueue: DispatchQueue.global(qos: .userInitiated)) { [weak self] result in
                guard let self = self else { return }
                switch result {
                case .success(let moyaResponse):
                    do {
                        let response = try moyaResponse.filterSuccessfulStatusCodes()

                        guard let show = try response.map([MediaItem].self, using: TraktAPIProvider.decoder).first(where: { $0.show != nil })?.show else {
                            DispatchQueue.main.async {
                                self.backToMainApp(withError: DeeplinkError.deeplinkNotFoundError)
                            }
                            return
                        }

                        DispatchQueue.main.async {
                            self.process(deeplink: DeeplinkType.episode(showId: "\(show.identifiers.trakt!)", season: season, episode: episode))
                        }
                    } catch {
                        DispatchQueue.main.async {
                            self.backToMainApp(withError: .parsingError(error: error))
                        }
                    }
                case .failure(let error):
                    DispatchQueue.main.async {
                        self.backToMainApp(withError: .fetchingError(error: error))
                    }
                }
            }
            return
        case .tmdbPeople(let peopleId):
            loadingLabel.text = String(localized: "Looking for people...")
            TraktAPIProvider.provider.request(.lookup(tmdbID: peopleId, type: .person),
                                              callbackQueue: DispatchQueue.global(qos: .userInitiated)) { [weak self] result in
                guard let self = self else { return }
                switch result {
                case .success(let moyaResponse):
                    do {
                        let response = try moyaResponse.filterSuccessfulStatusCodes()

                        let person = try response.map([PersonItem].self, using: TraktAPIProvider.decoder).first?.person

                        DispatchQueue.main.async {
                            self.performSegue(withIdentifier: "people",
                                              sender: person)
                        }
                    } catch {
                        DispatchQueue.main.async {
                            self.backToMainApp(withError: .parsingError(error: error))
                        }
                    }
                case .failure(let error):
                    DispatchQueue.main.async {
                        self.backToMainApp(withError: .fetchingError(error: error))
                    }
                }
            }
            return
        case .tmdbMovie(let id):
            loadingLabel.text = String(localized: "Looking for movie...")
            TraktAPIProvider.provider.request(.lookup(tmdbID: id, type: .movie),
                                              callbackQueue: DispatchQueue.global(qos: .userInitiated)) { [weak self] result in
                guard let self = self else { return }
                switch result {
                case .success(let moyaResponse):
                    do {
                        let response = try moyaResponse.filterSuccessfulStatusCodes()

                        guard let movie = try response.map([MediaItem].self, using: TraktAPIProvider.decoder).first(where: { $0.movie != nil })?.movie else {
                            DispatchQueue.main.async {
                                self.backToMainApp(withError: DeeplinkError.deeplinkNotFoundError)
                            }
                            return
                        }

                        DispatchQueue.main.async {
                            self.performSegue(withIdentifier: "media",
                                              sender: movie.mediaModel)
                        }
                    } catch {
                        DispatchQueue.main.async {
                            self.backToMainApp(withError: .parsingError(error: error))
                        }
                    }
                case .failure(let error):
                    DispatchQueue.main.async {
                        self.backToMainApp(withError: .fetchingError(error: error))
                    }
                }
            }
            return
        case .browseThisWeek:
            performSegue(withIdentifier: "browse this week", sender: nil)
        case .toWatch:
            performSegue(withIdentifier: "toWatch", sender: nil)
        case .toWatchMovies:
            performSegue(withIdentifier: "toWatchMovies", sender: nil)
        case .toWatchEpisodes:
            performSegue(withIdentifier: "toWatchEpisodes", sender: nil)
        case .history:
            performSegue(withIdentifier: "history", sender: nil)
        case .calendar:
            performSegue(withIdentifier: "calendar", sender: nil)
        case .search(let query):
            performSegue(withIdentifier: "search", sender: query)
        case .list(let userSlug, let listSlug):
            loadingLabel.text = String(localized: "Looking for list...")
            TraktAPIProvider.provider.request(.customList(userSlug: userSlug, listSlug: listSlug),
                                              callbackQueue: DispatchQueue.global(qos: .userInitiated)) { [weak self] result in
                guard let self = self else { return }
                switch result {
                case .success(let moyaResponse):
                    do {
                        let response = try moyaResponse.filterSuccessfulStatusCodes()

                        let list = try response.map(List.self, using: TraktAPIProvider.decoder)

                        DispatchQueue.main.async {
                            self.performSegue(withIdentifier: "list", sender: list)
                        }
                    } catch {
                        DispatchQueue.main.async {
                            self.backToMainApp(withError: .parsingError(error: error))
                        }
                    }
                case .failure(let error):
                    DispatchQueue.main.async {
                        self.backToMainApp(withError: .fetchingError(error: error))
                    }
                }
            }
            return
        case .migrate(let components):
            startMigrationLoadingTimer()
            handleMigrationDeeplink(components: components)

            UserDefaults.standard.synchronize()
            NSUbiquitousKeyValueStore.default.synchronize()

            DispatchQueue.main.asyncAfter(deadline: .now() + 15.0) { [weak self] in
                guard let self = self else { return }
                self.stopMigrationLoadingTimer()
                self.dismiss(animated: true) {
                    if let url = URL(string: "rippple://") {
                        if UIApplication.shared.canOpenURL(url) {
                            UIApplication.shared.open(url, options: [:], completionHandler: nil)
                        } else {
                            UIApplication.shared.open(url, options: [:], completionHandler: nil)
                        }
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                        exit(0)
                    }
                }
            }
            return
        }
    }

    private func nextMigrationLoadingMessage() -> String {
        if migrationLoadingMessageQueue.isEmpty {
            migrationLoadingMessageQueue = migrationLoadingMessages.shuffled()
        }
        return migrationLoadingMessageQueue.removeFirst()
    }

    private func startMigrationLoadingTimer() {
        stopMigrationLoadingTimer()
        migrationLoadingMessageQueue = migrationLoadingMessages.shuffled()
        loadingLabel.text = nextMigrationLoadingMessage()

        migrationLoadingTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            self.loadingLabel.text = self.nextMigrationLoadingMessage()
        }
    }

    private func stopMigrationLoadingTimer() {
        migrationLoadingTimer?.invalidate()
        migrationLoadingTimer = nil
    }

    private func backToMainApp(withError error: DeeplinkError) {
        let alertController = UIAlertController(title: String(localized: "Oooops"),
                                                message: nil,
                                                preferredStyle: .alert)

        let ok = UIAlertAction(title: String(localized: "Okay"), style: .cancel) { _ in
            self.dismiss(animated: true, completion: nil)
        }
        alertController.addAction(ok)

        switch error {
        case .parsingError(let error), .fetchingError(let error):
            print("Deeplink underlying error: \(error)")
            title = String(localized: "Error")
            alertController.message = String(localized: "An error occurred while loading your content. Please try again later. If the problem persists, please contact us (@ripppleapp) with a way to reproduce the issue.")
        case .unsupportedLinkError:
            alertController.message = String(localized: "Sorry, this type of link is not supported by Rippple.")
        case .deeplinkNotFoundError:
            alertController.message = String(localized: "Sorry, something impossible happened when trying to open something in Rippple.")
        }

        present(alertController, animated: true)
    }

    private func openComment(with id: Int64) {
        loadingLabel.text = String(localized: "Opening comment...")
        TraktAPIProvider.provider.request(TraktAPIService.commentMediaItem(id: id),
                                          callbackQueue: DispatchQueue.global(qos: .userInitiated)) { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .success(let moyaResponse):
                do {
                    let response = try moyaResponse.filterSuccessfulStatusCodes()

                    let mediaItem = try response.map(MediaItem.self, using: TraktAPIProvider.decoder)

                    let mediaModel = MediaModel(item: mediaItem)
                    switch mediaModel {
                    case .list:
                        DispatchQueue.main.async {
                            self.backToMainApp(withError: .unsupportedLinkError)
                        }
                    default:
                        break
                    }

                    DispatchQueue.main.async {
                        self.openComment(with: id, mediaModel: mediaModel)
                    }
                } catch {
                    DispatchQueue.main.async {
                        self.backToMainApp(withError: .parsingError(error: error))
                    }
                }
            case .failure(let error):
                DispatchQueue.main.async {
                    self.backToMainApp(withError: .fetchingError(error: error))
                }
            }
        }
    }

    private func openComment(with id: Int64, mediaModel: MediaModel) {
        TraktAPIProvider.provider.request(TraktAPIService.comment(id: id),
                                          callbackQueue: DispatchQueue.global(qos: .userInitiated)) { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .success(let moyaResponse):
                do {
                    let response = try moyaResponse.filterSuccessfulStatusCodes()

                    let comment = try response.map(Comment.self, using: TraktAPIProvider.decoder)

                    if comment.parentIdentifier != 0 {
                        self.openComment(with: comment.parentIdentifier,
                                         mediaModel: mediaModel)
                        return
                    }

                    let commentModel = CommentModel(media: mediaModel,
                                                    comment: comment,
                                                    spoilerStrategy: SpoilerStrategy.showAllSpoilers)

                    DispatchQueue.main.async {
                        self.performSegue(withIdentifier: "deeplink",
                                          sender: CommentsCoordinator.ListType.replies(commentModel, false))
                    }
                } catch {
                    DispatchQueue.main.async {
                        self.backToMainApp(withError: .parsingError(error: error))
                    }
                }
            case .failure(let error):
                DispatchQueue.main.async {
                    self.backToMainApp(withError: .fetchingError(error: error))
                }
            }
        }
    }

    func navigationController(_ navigationController: UINavigationController,
                              willShow viewController: UIViewController,
                              animated: Bool) {
        if navigationController.viewControllers.first == self, viewController != self {
            navigationController.isNavigationBarHidden = false
            navigationController.setViewControllers([viewController], animated: false)
            let buttonItem = UIBarButtonItem(systemItem: .close,
                                             primaryAction: UIAction(handler: { _ in
                                                 viewController.dismiss(animated: true, completion: nil)
                                             }))
            buttonItem.style = .plain
            viewController.navigationItem.leftBarButtonItems = [buttonItem]
        }
    }

    private func handleMigrationDeeplink(components: URLComponents) {
        guard let queryItems = components.queryItems else {
            print("[Migration Deeplink] No query items found")
            return
        }

        // Define allowed UserDefaults keys
        let allUserDefaultsKeys: Set = ["ActivityViewController.currentFilter",
                                        "Badge.mode",
                                        "BrowseConfigManager.currentConfig",
                                        "CalendarSettings.addAnticipatedMovies",
                                        "CalendarSettings.addAnticipatedShows",
                                        "CalendarSettings.addTrendingMovies",
                                        "CalendarSettings.addTrendingShows",
                                        "CalendarSettings.filtersShowToWatch",
                                        "CalendarSettings.hideHiddenMovies",
                                        "CalendarSettings.hideHiddenShows",
                                        "CalendarSettings.myMovies",
                                        "CalendarSettings.myShows",
                                        "CollectionViewController.currentFilter",
                                        "CollectionViewController.currentSorting",
                                        "CommentsCoordinator.sort",
                                        "CountryManager.disabled",
                                        "CountryManager.displayInLists",
                                        "CountryManager.favoritesOnly",
                                        "CountryManager.userCountry",
                                        "CustomListsViewController.customList",
                                        "CustomListsViewController.displayList",
                                        "CustomListsViewController.standardList",
                                        "EmojiReactionsSettings.enabled",
                                        "EmojiReactionsSettings.shower",
                                        "EpisodeNotificationsManager.groupEpisodes",
                                        "EpisodeNotificationsManager.toWatchEpisodeRelease",
                                        "EpisodeNotificationsManager.toWatchSeasonPremiere",
                                        "EpisodeNotificationsManager.toWatchShowPremiere",
                                        "EpisodeNotificationsManager.watchlistEpisodeRelease",
                                        "EpisodeNotificationsManager.watchlistSeasonPremiere",
                                        "EpisodeNotificationsManager.watchlistShowPremiere",
                                        "EpisodeToWatchSettings.allWatched",
                                        "EpisodeToWatchSettings.collected",
                                        "EpisodeToWatchSettings.likedLists",
                                        "EpisodeToWatchSettings.lists",
                                        "EpisodeToWatchSettings.groupMode",
                                        "EpisodeToWatchSettings.otherLists",
                                        "EpisodeToWatchSettings.recommended",
                                        "EpisodeToWatchSettings.reverse",
                                        "EpisodeToWatchSettings.smartSearches",
                                        "EpisodeToWatchSettings.sort",
                                        "EpisodeToWatchSettings.stats",
                                        "EpisodeToWatchSettings.upcoming",
                                        "EpisodeToWatchSettings.watched",
                                        "EpisodeToWatchSettings.watchlist",
                                        "ForYouViewController.currentFilter",
                                        "GeneralSettings.addtowatchlistautolistsync",
                                        "GeneralSettings.addtowatchlistautowatchedsync",
                                        "GeneralSettings.comments",
                                        "GeneralSettings.commentscount",
                                        "GeneralSettings.detailepisodetitle",
                                        "GeneralSettings.dragging",
                                        "GeneralSettings.droppedshows",
                                        "GeneralSettings.droppedShowsMonths",
                                        "GeneralSettings.listsepisodetitle",
                                        "GeneralSettings.towatchepisodetitle",
                                        "GeneralSettings.watchlistaddback",
                                        "GridViewController.edgeToEdgeLayout",
                                        "GridViewController.itemsPerRow",
                                        "LibrarySideBarExpanded",
                                        "LikedListsSideBarExpanded",
                                        "ListsSideBarExpanded",
                                        "MainTabBarController.selectedTab",
                                        "MainTabBarController.tab.positions",
                                        "ManualRemoteNotificationsManager.appUpdate",
                                        "ManualRemoteNotificationsManager.blogPost",
                                        "MovieNotificationsManager.toWatchMovieRelease",
                                        "MovieNotificationsManager.watchlistMovieRelease",
                                        "MovieToWatchSettings.collected",
                                        "MovieToWatchSettings.likedLists",
                                        "MovieToWatchSettings.lists",
                                        "MovieToWatchSettings.groupMode",
                                        "MovieToWatchSettings.otherLists",
                                        "MovieToWatchSettings.recommended",
                                        "MovieToWatchSettings.reverse",
                                        "MovieToWatchSettings.smartSearches",
                                        "MovieToWatchSettings.sort",
                                        "MovieToWatchSettings.stats",
                                        "MovieToWatchSettings.upcoming",
                                        "MovieToWatchSettings.watchlist",
                                        "RecommendedViewController.currentFilter",
                                        "RecommendedViewController.currentSorting",
                                        "SeasonsRatingsViewController.currentFilter",
                                        "SidebarViewController.selectedIndex.row",
                                        "SidebarViewController.selectedIndex.section",
                                        "Swipe.ToWatch.default",
                                        "Swipe.ToWatch.secondary",
                                        "ToWatchViewController.currentType",
                                        "TrendingNotificationsManager.trendingMovies",
                                        "TrendingNotificationsManager.trendingShows",
                                        "UpcomingLabelManager.labelStyle",
                                        "WallViewController.savedFilter",
                                        "WatchlistViewController.currentFilter",
                                        "WatchlistViewController.currentSorting",
                                        "WatchedViewController.currentFilter",
                                        "WatchedViewController.currentSorting",
                                        "DVDMovieNotificationsManager.toWatchMovieRelease",
                                        "ActivityNotificationsManager.activityNewFollower",
                                        "ActivityNotificationsManager.activityNewFollowRequest",
                                        "ActivityNotificationsManager.activityNewCollaboration",
                                        "ActivityNotificationsManager.backgroundRefresh",
                                        "ActivityNotificationsManager.commentNewMention",
                                        "ActivityNotificationsManager.commentNewReply",
                                        "ActivityNotificationsManager.commentNewLikes",
                                        "AnticipatedNotificationsManager.anticipatedShows",
                                        "AnticipatedNotificationsManager.anticipatedMovies",
                                        "Stinger.alert.type",
                                        "AppManager.currentUserInterfaceStyle",
                                        "AppManager.currentTint",
                                        "AppManager.tintedAppearance"]

        let ubiquitousKeys: Set = ["ShelfManager.shelf",
                                   "EpisodeToWatchManager.pinnedShows",
                                   "MovieToWatchManager.pinnedMovies",
                                   "SmartSearch.movies",
                                   "SmartSearch.shows",
                                   "RecentlyViewedManager.items",
                                   "CommentDraftManager.drafts"]

        let dataUserDefaultsKeys: Set = ["CustomListsViewController.customList",
                                         "MainTabBarController.tab.positions",
                                         "EpisodeToWatchSettings.otherLists",
                                         "MovieToWatchSettings.otherLists",
                                         "WallViewController.savedFilter",
                                         "NotesManager.notes",
                                         "ListsManager.lists",
                                         "CollaborationsManager.collaborations"]

        let dataUbiquitousKeys: Set = ["EpisodeToWatchManager.pinnedShows",
                                       "MovieToWatchManager.pinnedMovies",
                                       "SmartSearch.movies",
                                       "SmartSearch.shows",
                                       "RecentlyViewedManager.items",
                                       "CommentDraftManager.drafts"]

        // Combine all allowed keys
        let allowedKeys = allUserDefaultsKeys.union(ubiquitousKeys)

        print("[Migration Deeplink] Processing \(queryItems.count) key-value pairs")

        for queryItem in queryItems {
            let key = queryItem.name
            let isUbiquitousKey = ubiquitousKeys.contains(key)

            // Validate key is in allowed set (or is a dynamic ListViewController key)
            let isDynamicListViewControllerKey = key.hasPrefix("ListViewController.") &&
                (key.contains(".currentFilter") || key.contains(".currentSorting"))
            let isDynamicCountryManagerKey = key.hasPrefix("CountryManager.favoriteProviders.") &&
                key.split(separator: ".").count == 3

            guard isDynamicListViewControllerKey || isDynamicCountryManagerKey || allowedKeys.contains(key) else {
                print("[Migration Deeplink] Skipping unknown key: \(key)")
                continue
            }

            guard let valueString = queryItem.value else {
                print("[Migration Deeplink] \(key): <nil>")
                continue
            }

            // Handle dynamic ListViewController keys (currentFilter/currentSorting)
            if isDynamicListViewControllerKey {
                handleListViewControllerKey(key: key, valueString: valueString)
                continue
            }

            // The old on/off drop toggle is gone: the 6-month default applies.
            if key == "GeneralSettings.droppedshows" {
                print("[Migration Deeplink] \(key): ignored, the drop period starts at 6 months")
                continue
            }

            // AppManager.currentTint: store in app group and apply via UIApplication
            if key == "AppManager.currentTint", let rawValue = Int(valueString),
               let tint = RipppleTintColor(rawValue: rawValue) {
                UserDefaults(suiteName: "group.tv.trakt.rippple")?.set(rawValue, forKey: key)
                DispatchQueue.main.async {
                    UIApplication.shared.setTintColor(tint: tint)
                }
                print("[Migration Deeplink] \(key): \(tint.name) (RipppleTintColor), applied via setTintColor")
                continue
            }

            if key == "AppManager.tintedAppearance" {
                let enabled = valueString == "1" || valueString.lowercased() == "true"
                DispatchQueue.main.async {
                    UIApplication.shared.setTintedAppearance(enabled: enabled)
                }
                print("[Migration Deeplink] \(key): \(enabled) (Bool), applied via setTintedAppearance")
                continue
            }

            let shouldStoreAsData = dataUserDefaultsKeys.contains(key) ||
                dataUbiquitousKeys.contains(key) ||
                isDynamicCountryManagerKey

            if shouldStoreAsData, let data = Data(base64Encoded: valueString) {
                print("[Migration Deeplink] \(key): <Data> (base64 length: \(valueString.count))")

                if isUbiquitousKey {
                    NSUbiquitousKeyValueStore.default.set(data, forKey: key)
                } else {
                    UserDefaults.standard.set(data, forKey: key)
                }
            } else if shouldStoreAsData {
                print("[Migration Deeplink] \(key): invalid Data payload")
            } else {
                if valueString == "1" || valueString.lowercased() == "true" {
                    if isUbiquitousKey {
                        NSUbiquitousKeyValueStore.default.set(true, forKey: key)
                    } else {
                        UserDefaults.standard.set(true, forKey: key)
                    }
                    print("[Migration Deeplink] \(key): true (Bool)")
                } else if valueString == "0" || valueString.lowercased() == "false" {
                    if isUbiquitousKey {
                        NSUbiquitousKeyValueStore.default.set(false, forKey: key)
                    } else {
                        UserDefaults.standard.set(false, forKey: key)
                    }
                    print("[Migration Deeplink] \(key): false (Bool)")
                } else if let intValue = Int(valueString) {
                    if isUbiquitousKey {
                        NSUbiquitousKeyValueStore.default.set(intValue, forKey: key)
                    } else {
                        UserDefaults.standard.set(intValue, forKey: key)
                    }
                    print("[Migration Deeplink] \(key): \(intValue) (Int)")
                } else if let doubleValue = Double(valueString) {
                    if isUbiquitousKey {
                        NSUbiquitousKeyValueStore.default.set(doubleValue, forKey: key)
                    } else {
                        UserDefaults.standard.set(doubleValue, forKey: key)
                    }
                    print("[Migration Deeplink] \(key): \(doubleValue) (Double)")
                } else {
                    if isUbiquitousKey {
                        NSUbiquitousKeyValueStore.default.set(valueString, forKey: key)
                    } else {
                        UserDefaults.standard.set(valueString, forKey: key)
                    }
                    print("[Migration Deeplink] \(key): \(valueString) (String)")
                }
            }
        }
    }

    private func handleListViewControllerKey(key: String, valueString: String) {
        let components = key.components(separatedBy: ".")
        guard components.count == 3 else {
            print("[Migration Deeplink] \(key): \(valueString)")
            return
        }

        guard let intValue = Int(valueString) else {
            print("[Migration Deeplink] \(key): \(valueString)")
            return
        }

        UserDefaults.standard.set(intValue, forKey: key)
        print("[Migration Deeplink] \(key): \(intValue) (Int)")
    }
}

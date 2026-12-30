//
//  AppDelegate.swift
//  Rippple
//
//  Created by Kevin Cador on 04/11/2017.
//  Copyright © Trakt. All rights reserved.
//

import AlamofireNetworkActivityIndicator
import AppIntents
import BackgroundTasks
import NVActivityIndicatorView
import Receiver
import SwiftUI
import UIKit

// Push management
import UserNotifications

enum ApplicationLifecycle {
    case didFinishLaunching
    case didBecomeActive(Double)
    case didEnterBackground
}

let (applicationLifecycleTransmitter, applicationLifecycleReceiver) = Receiver<ApplicationLifecycle>.make(with: .hot)
let (pushTokenReceiveAndUpdatedTransmitter, pushTokenReceiveAndUpdatedReceiver) = Receiver<Error?>.make(with: .hot)
let (remoteNotificationsEndpointUpdatedTransmitter, remoteNotificationsEndpointUpdatedReceiver) = Receiver<String>.make(with: .warm(upTo: 1))
let (testPushTransmitter, testPushReceiver) = Receiver<String>.make(with: .hot)
let (commandTransmitter, commandReceiver) = Receiver<UIKeyCommand>.make(with: .hot)

enum RipppleAppearance {
    static let switchTintColor = UIColor(dynamicProvider: { _ in
        UIColor(asset: .globalTint).darker(amount: 0.3)
    })
}

private struct RipppleSwitchToggleStyle: ToggleStyle {
    func makeBody(configuration: ToggleStyleConfiguration) -> some View {
        Toggle(configuration)
            .toggleStyle(.switch)
            .tint(Color(uiColor: RipppleAppearance.switchTintColor))
    }
}

struct RipppleHostedView<Content: View>: View {
    let content: Content

    var body: some View {
        content
            .toggleStyle(RipppleSwitchToggleStyle())
    }
}

struct RipppleList<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        SwiftUI.List {
            Group {
                content
            }
            .listRowBackground(Color(uiColor: .ripppleGroupedCardBackground))
        }
        .scrollContentBackground(.hidden)
        .background(Color(uiColor: .ripppleGroupedViewBackground))
    }
}

struct RipppleForm<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        Form {
            Group {
                content
            }
            .listRowBackground(Color(uiColor: .ripppleGroupedCardBackground))
        }
        .scrollContentBackground(.hidden)
        .background(Color(uiColor: .ripppleGroupedViewBackground))
    }
}

@MainActor
class RipppleHostingController<Content: View>: UIHostingController<RipppleHostedView<Content>> {
    init(rootView: Content) {
        super.init(rootView: RipppleHostedView(content: rootView))
    }

    init?(coder aDecoder: NSCoder, rootView: Content) {
        super.init(coder: aDecoder, rootView: RipppleHostedView(content: rootView))
    }

    @objc dynamic required init?(coder aDecoder: NSCoder) {
        return nil
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .ripppleViewBackground
    }

    func setRootView(_ rootView: Content) {
        self.rootView = RipppleHostedView(content: rootView)
    }
}

@UIApplicationMain
class AppDelegate: UIResponder, UIApplicationDelegate {
    private let disposeBag = DisposeBag()
    private var backgroundRefresh: BackgroundRefresh?
    private var lastRegisteredPushInformation: PushInformationModel?

    override init() {
        super.init()
        AppDependencyManager.shared.add(dependency: ToWatchWidgetActionHandler.app)
        AppDependencyManager.shared.add(dependency: WatchingControlWidgetActionHandler.app)
    }

    private lazy var debouncedRegisterForPushNotifications = Debouncer(delay: 1.0) { [weak self] in
        guard SessionManager.shared.isLoggedIn else { return }
        guard let self = self else { return }
        self.registerForPushNotifications()
    }

    private lazy var debouncedUpdatePushInformation = Debouncer(delay: 1.0) { [weak self] in
        guard SessionManager.shared.isLoggedIn, let endpointARN = endpointARN else { return }
        guard let self = self else { return }
        self.updatePushInformation(endpointARN: endpointARN)
    }

    private lazy var debouncedRemovePushInformation = Debouncer(delay: 1.0) { [weak self] in
        guard SessionManager.shared.isLoggedOut, let endpointARN = endpointARN else { return }
        guard let self = self else { return }
        self.removePushInformation(endpointARN: endpointARN)
    }

    func application(_ application: UIApplication, configurationForConnecting connectingSceneSession: UISceneSession, options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let mode = [SceneDelegate.WindowMode.media, .profile].first { mode in
            options.userActivities.contains { $0.activityType == mode.activityType }
        } ?? .main
        return UISceneConfiguration(name: mode.rawValue, sessionRole: connectingSceneSession.role)
    }

    func application(_ application: UIApplication, didDiscardSceneSessions sceneSessions: Set<UISceneSession>) {
        for session in sceneSessions {
            SceneDelegate.discardMediaWindow(for: session)
        }
    }

    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        // Override point for customization after application launch.

        UserDefaults.standard.register(defaults: ["MovieToWatchSettings.upcoming": true,
                                                  "EpisodeToWatchSettings.upcoming": true,
                                                  "MovieToWatchSettings.stats": true,
                                                  "EpisodeToWatchSettings.stats": true,
                                                  "GeneralSettings.dragging": true,
                                                  "GeneralSettings.actorEpisodeCountSpoilers": true,
                                                  "GeneralSettings.episodeImageSpoilers": true,
                                                  "Stinger.alert.type": true,
                                                  "GeneralSettings.comments": true,
                                                  "GeneralSettings.droppedShowsMonths": 6,
                                                  "CalendarSettings.filtersShowToWatch": true,
                                                  "CalendarSettings.addTrendingShows": true,
                                                  "CalendarSettings.addAnticipatedShows": true,
                                                  "CalendarSettings.addTrendingMovies": true,
                                                  "CalendarSettings.addAnticipatedMovies": true,
                                                  "CalendarSettings.myShows": true,
                                                  "CalendarSettings.myMovies": true,
                                                  "CalendarSettings.hideHiddenMovies": true,
                                                  "CalendarSettings.hideHiddenShows": true,
                                                  "CalendarSettings.hideRecentlyWatchedMovies": false,
                                                  "CalendarSettings.hideRecentlyWatchedShows": false,
                                                  "EpisodeNotificationsManager.groupEpisodes": true,
                                                  "EpisodeNotificationsManager.reduceBasedOnProgress": true,
                                                  "EpisodeNotificationsManager.postponeNighttimeNotifications": true,
                                                  "EpisodeNotificationsManager.watchlistShowPremiere": true,
                                                  "EpisodeNotificationsManager.watchlistSeasonPremiere": true,
                                                  "EpisodeNotificationsManager.watchlistShowFinale": true,
                                                  "EpisodeNotificationsManager.watchlistSeasonFinale": true,
                                                  "EpisodeNotificationsManager.watchlistEpisodeRelease": true,
                                                  "EpisodeNotificationsManager.toWatchShowPremiere": true,
                                                  "EpisodeNotificationsManager.toWatchSeasonPremiere": true,
                                                  "EpisodeNotificationsManager.toWatchShowFinale": true,
                                                  "EpisodeNotificationsManager.toWatchSeasonFinale": true,
                                                  "EpisodeNotificationsManager.toWatchEpisodeRelease": true,
                                                  "MovieNotificationsManager.watchlistMovieRelease": true,
                                                  "MovieNotificationsManager.toWatchMovieRelease": true,
                                                  "ActivityNotificationsManager.commentNewLikes": true,
                                                  "ActivityNotificationsManager.commentNewReply": true,
                                                  "ActivityNotificationsManager.commentNewMention": true,
                                                  "ActivityNotificationsManager.activityNewFollower": true,
                                                  "ActivityNotificationsManager.activityNewFollowRequest": true,
                                                  "ActivityNotificationsManager.activityNewCollaboration": true,
                                                  "ActivityNotificationsManager.backgroundRefresh": true,
                                                  "DVDMovieNotificationsManager.watchlistMovieRelease": true,
                                                  "DVDMovieNotificationsManager.toWatchMovieRelease": true,
                                                  "StreamingMovieNotificationsManager.watchlistMovieRelease": true,
                                                  "StreamingMovieNotificationsManager.toWatchMovieRelease": true,
                                                  "TrendingNotificationsManager.trendingShows": true,
                                                  "TrendingNotificationsManager.trendingMovies": true,
                                                  "AnticipatedNotificationsManager.anticipatedShows": true,
                                                  "AnticipatedNotificationsManager.anticipatedMovies": true,
                                                  "ManualRemoteNotificationsManager.appUpdate": true,
                                                  "ManualRemoteNotificationsManager.blogPost": true,
                                                  "ToWatchViewController.currentType": 1,
                                                  "CountryManager.displayInLists": true,
                                                  "AppManager.tintedAppearance": false,
                                                  "GeneralSettings.commentscount": 1,
                                                  "EmojiReactionsSettings.enabled": true,
                                                  "EmojiReactionsSettings.shower": true])

        #if DEBUG
        // The session tests drive the session themselves, with no manager reacting on the side. A run that was stopped
        // midway may have left its token behind.
        if KeychainStore.usesTestStore {
            KeychainStore.removeToken()
            return true
        }
        #endif

        SessionManager.shared.wakeUp { _ in }

        let existingVersion = UserDefaults.standard.object(forKey: "CurrentVersionNumber") as? String
        let appVersionNumber = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as! String

        if existingVersion != appVersionNumber {
            UserDefaults.standard.set(appVersionNumber, forKey: "CurrentVersionNumber")
            UserDefaults.standard.synchronize()
            // Check if we have a current user, if so, it means it's an old user that updated the app and not a new install
            if UserDefaults.standard.data(forKey: "Rippple.currentUser") != nil {
                DeeplinkManager.shared.registerDeeplink(url: URL(string: "ripl://whatsnew")!)
            }
        }

        // DeeplinkManager.shared.registerDeeplink(url: URL(string: "ripl://whatsnew")!)
        // DeeplinkManager.shared.registerDeeplink(url: URL(string: "ripl://comments/160618")!)
        // DeeplinkManager.shared.registerDeeplink(url: URL(string: "ripl://people/quentin-krog")!)
        // DeeplinkManager.shared.registerDeeplink(url: URL(string: "https://app.trakt.tv/people/quentin-krog")!)

        // DeeplinkManager.shared.registerDeeplink(url: URL(string: "ripl://tmdb/shows/97546")!)
        // DeeplinkManager.shared.registerDeeplink(url: URL(string: "ripl://tmdb/shows/97546/seasons/3")!)
        // DeeplinkManager.shared.registerDeeplink(url: URL(string: "ripl://tmdb/shows/97546/seasons/3/episodes/2")!)
        // DeeplinkManager.shared.registerDeeplink(url: URL(string: "ripl://tmdb/people/58224")!)
        // DeeplinkManager.shared.registerDeeplink(url: URL(string: "ripl://tmdb/movies/502356")!)

        /*

         *Comments*
         ripl://comments/142442 -> Episode
         ripl://comments/161705 -> Season
         ripl://comments/157283 -> Show
         ripl://comments/160618 -> Movie
         ripl://comments/128216 -> List
         ripl://comments/140812 -> Reply

         *People, Shows, Movies, Users*
         ripl://people/quentin-krog -> Ok
         ripl://shows/star-trek-discovery -> Ok
         ripl://shows/star-trek-discovery/seasons/1/episodes/1 -> Ok
         ripl://movies/thor-ragnarok-2017 -> Ok
         ripl://users/kcador -> Ok

         *TMDb*
         ripl://tmdb/shows/97546 -> Ok
         ripl://tmdb/shows/97546/seasons/3 -> Ok
         ripl://tmdb/shows/97546/seasons/3/episodes/2 -> Ok
         ripl://tmdb/people/58224 -> Ok
         ripl://tmdb/movies/502356 -> Ok

         *Rippple*
         ripl://whatsnew -> Ok
         ripl://settings/notifications -> Ok

         *Search*
         ripl://search/[query]

         */

        // DeeplinkManager.shared.registerDeeplink(url: URL(string: "ripl://search")!)

        #if targetEnvironment(macCatalyst)
        UIView.appearance().tintColor = UIColor(asset: .globalTint)
        #else
        let view = UIView.appearance(whenContainedInInstancesOf: [UIAlertController.self])
        view.tintColor = UIColor(asset: .globalTint)
        #endif
        AppManager.shared.setup()
        LibrarySyncLock.shared.setup()
        #if targetEnvironment(macCatalyst)
        MCPServerManager.shared.setup()
        LibrarySyncManager.shared.setup()
        #endif

        UISwitch.appearance().onTintColor = RipppleAppearance.switchTintColor
        NVActivityIndicatorView.DEFAULT_COLOR = UIColor(asset: .globalTint)

        UserManager.shared.startManaging()

        LivingPosterManager.shared.setup()
        ImagesManager.shared.setup()

        NetworkActivityIndicatorManager.shared.isEnabled = true

        ProductManager.shared.reloadProducts()
        PurchaseManager.shared.setup()

        TraktStatusCheckManager.shared.setup()

        LikeManager.shared.startManaging()
        ReactionsManager.shared.startManaging()
        MediaReactionsManager.shared.startManaging()

        ToWatchSearchManager.shared.setup()
        HiddenMediaManager.shared.setup()

        ProgressManager.shared.setup()
        PinnedShowsManager.shared.setup()
        PinnedMoviesManager.shared.setup()
        EpisodeToWatchManager.shared.setup()
        MovieToWatchManager.shared.setup()
        // Make sure the config manager is running when the ShelfManager is used.
        _ = BrowseConfigManager.shared.shelfConfig
        ShelfManager.shared.setup()

        NotificationRebuildLog.shared.setup()
        AnticipatedNotificationsManager.shared.setup()
        EpisodeNotificationsManager.shared.setup()
        MovieNotificationsManager.shared.setup()
        DVDMovieNotificationsManager.shared.setup()
        StreamingMovieNotificationsManager.shared.setup()

        NotificationCenterManager.shared.setup()

        // Remote push setup config
        RemoteNotificationsManager.shared.configure()
        if RemoteNotificationsManager.shared.isConfigured {
            if SessionManager.shared.isLoggedIn {
                registerForPushNotifications()
            }

            onSettingsChangedReceiver.hotOnly().listen { [weak self] _ in
                guard let self = self else { return }
                if SessionManager.shared.isLoggedIn {
                    self.debouncedRegisterForPushNotifications.call()
                } else if SessionManager.shared.isLoggedOut {
                    self.debouncedRemovePushInformation.call()
                }
            }.disposed(by: disposeBag)

            onNotificationsSettingsChangedReceiver.listen { [weak self] update in
                guard let self = self else { return }
                switch update {
                case .changed:
                    self.debouncedUpdatePushInformation.call()
                case .forced:
                    guard SessionManager.shared.isLoggedIn, let endpointARN = endpointARN else { return }
                    self.updatePushInformation(endpointARN: endpointARN, force: true, syncTopics: true)
                }
            }.disposed(by: disposeBag)

            onLiveActivityStartTokenChangedReceiver.listen { [weak self] in
                guard let self = self else { return }
                let customUserData = self.endpointCustomUserData()
                Task { [weak self] in
                    await self?.registerLiveActivityStartEndpoint(customUserData: customUserData)
                    await MainActor.run {
                        self?.debouncedUpdatePushInformation.call()
                    }
                }
            }.disposed(by: disposeBag)
        }

        // End remote push stuff

        WidgetManager.shared.setup()
        // Trakt saved filters were replaced by smart lists: drop the cache left by earlier versions.
        UserDefaults.standard.removeObject(forKey: "SavedFiltersManager.savedFilters")
        RecentlyViewedManager.shared.setup()
        TrendingSearchManager.shared.setup()
        OpenActionManager.shared.setup()

        WatchlistManager.shared.setup()
        SpotlightManager.shared.setup()
        CompletedShowsManager.shared.setup()
        DroppedShowsManager.shared.setup()
        WatchedManager.shared.setup()
        SyncWatchedManager.shared.setup()
        UserFavoritesManager.shared.setup()
        CollectionManager.shared.setup()
        FollowManager.shared.setup()
        FollowingActivityManager.shared.setup()
        ForYouRailManager.shared.setup()
        OwnCommentsManager.shared.setup()
        ListsManager.shared.setup()
        CollaborationsManager.shared.setup()

        NotesManager.shared.setup()

        FilterManager.shared.setup()

        if #available(macCatalyst 27.3, *) {
            LiveActivityManager.shared.setup()
        }

        CalendarManager.shared.setup()

        BGTaskScheduler.shared.register(forTaskWithIdentifier: "tv.trakt.towatch.refresh", using: .main) { [weak self] task in
            MainActor.assumeIsolated {
                guard let self = self else { return }
                let refresh = BackgroundRefresh(task: task)
                self.backgroundRefresh = refresh
                refresh.start()
            }
        }

        NotificationCenter.default.addObserver(self,
                                               selector: #selector(ubiquitousKeyValueStoredidChangeExternally),
                                               name: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
                                               object: nil)
        NSUbiquitousKeyValueStore.default.synchronize()

        applicationLifecycleTransmitter.broadcast(.didFinishLaunching)

        let menuConfiguration = UIMainMenuSystem.Configuration()

        menuConfiguration.findingConfiguration.style = .search
        menuConfiguration.newScenePreference = .included
        menuConfiguration.documentPreference = .removed
        menuConfiguration.printingPreference = .removed
        menuConfiguration.findingPreference = .included
        menuConfiguration.inspectorPreference = .removed
        menuConfiguration.toolbarPreference = .removed
        menuConfiguration.textFormattingPreference = .included
        menuConfiguration.sidebarPreference = .included

        UIMainMenuSystem.shared.setBuildConfiguration(menuConfiguration) { builder in
            builder.insertElements([UIKeyCommand(title: String(localized: "Reload"),
                                                 image: UIImage(systemName: "arrow.clockwise"),
                                                 action: #selector(self.refreshAll(_:)),
                                                 input: "R",
                                                 modifierFlags: .command,
                                                 discoverabilityTitle: String(localized: "Reload"))],
                                   beforeMenu: .close)
        }

        return true
    }

    private var showsSmartSearch = SmartSearch.smartSearches(for: .show) {
        didSet {
            if showsSmartSearch != oldValue {
                onShowSmartSearchChangedTransmitter.broadcast(1)
            }
        }
    }

    private var moviesSmartSearch = SmartSearch.smartSearches(for: .movie) {
        didSet {
            if moviesSmartSearch != oldValue {
                onMovieSmartSearchChangedTransmitter.broadcast(1)
            }
        }
    }

    @objc private func ubiquitousKeyValueStoredidChangeExternally() {
        showsSmartSearch = SmartSearch.smartSearches(for: .show)
        moviesSmartSearch = SmartSearch.smartSearches(for: .movie)
    }
}

private var endpointARN: String? {
    get {
        return UserDefaults.standard.string(forKey: "Rippple.endpointArnForSNS")
    }
    set(newEndpointARN) {
        UserDefaults.standard.set(newEndpointARN, forKey: "Rippple.endpointArnForSNS")
        UserDefaults.standard.synchronize()
        if let newEndpointARN = newEndpointARN {
            remoteNotificationsEndpointUpdatedTransmitter.broadcast(newEndpointARN)
        }
    }
}

private var token: String? {
    get {
        return UserDefaults.standard.string(forKey: "Rippple.pushToken")
    }
    set(newToken) {
        UserDefaults.standard.set(newToken, forKey: "Rippple.pushToken")
        UserDefaults.standard.synchronize()
    }
}

extension AppDelegate {
    func application(_ application: UIApplication,
                     didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        if !RemoteNotificationsManager.shared.isConfigured {
            // Do nothing, remote push is not configured
            pushTokenReceiveAndUpdatedTransmitter.broadcast(NSError(domain: "Rippple", code: 0, userInfo: nil))
            return
        }
        guard SessionManager.shared.isLoggedIn else { return }

        let tokenParts = deviceToken.map { data -> String in
            String(format: "%02.2hhx", data)
        }

        let latestToken = tokenParts.joined()

        registerEndpoint(pushToken: latestToken)
    }

    func application(_ application: UIApplication,
                     didFailToRegisterForRemoteNotificationsWithError error: Error) {
        print("Failed to register: \(error)")
        pushTokenReceiveAndUpdatedTransmitter.broadcast(error)
    }

    /// Registers on every launch, as AWS recommends: SNS returns the existing endpoint for this token,
    /// or creates a new one when the saved endpoint no longer exists.
    private func registerEndpoint(pushToken: String) {
        token = pushToken

        let customUserData = endpointCustomUserData()

        Task { [weak self] in
            do {
                let registeredEndpointARN = try await RemoteNotificationsManager.shared.createEndpoint(
                    token: pushToken,
                    customUserData: customUserData
                )
                // Re-enables an endpoint that SNS disabled after a failed delivery.
                try await RemoteNotificationsManager.shared.updateEndpoint(endpointARN: registeredEndpointARN,
                                                                           customUserData: customUserData)
                await self?.registerLiveActivityStartEndpoint(customUserData: customUserData)
                await MainActor.run {
                    guard let self = self else { return }
                    if endpointARN != registeredEndpointARN {
                        print("🎉 endpoint ARN from remote notifications API: \(registeredEndpointARN)")
                        endpointARN = registeredEndpointARN
                    }
                    self.updatePushInformation(endpointARN: registeredEndpointARN,
                                               force: true,
                                               deduplicateRegistration: true)
                }
            } catch {
                await MainActor.run {
                    print("💀 Remote notifications endpoint registration Error: \(error)")
                    pushTokenReceiveAndUpdatedTransmitter.broadcast(error)
                }
            }
        }
    }

    /// The Live Activity's push-to-start token gets its own SNS endpoint, created like the device's one. A failure
    /// keeps the endpoint saved before and never blocks the device's registration.
    private func registerLiveActivityStartEndpoint(customUserData: String) async {
        guard RemoteNotificationsManager.shared.isConfigured, SessionManager.shared.isLoggedIn,
              let startToken = UserDefaults.standard.string(forKey: "LiveActivityManager.pushToStartToken") else { return }

        do {
            let startEndpointARN = try await RemoteNotificationsManager.shared.createEndpoint(
                token: startToken,
                customUserData: customUserData
            )
            try await RemoteNotificationsManager.shared.updateEndpoint(endpointARN: startEndpointARN,
                                                                       customUserData: customUserData)
            UserDefaults.standard.set(startEndpointARN, forKey: "LiveActivityManager.pushToStartEndpointARN")
        } catch {
            print("💀 Live Activity start endpoint registration Error: \(error)")
        }
    }

    private func updatePushInformation(endpointARN: String,
                                       force: Bool = false,
                                       deduplicateRegistration: Bool = false,
                                       syncTopics: Bool = false) {
        guard let traktSlug = UserManager.shared.currentUser?.slug else { return }

        let pushInfo = PushInformationModel(traktId: traktSlug,
                                            enpointARN: endpointARN,
                                            environement: endpointEnvironment(),
                                            premium: PurchaseManager.shared.purchased ? "VIP" : "non-VIP",
                                            commentNewLikes: ActivityNotificationsManager.shared.commentNewLikes,
                                            commentNewReply: ActivityNotificationsManager.shared.commentNewReply,
                                            commentNewMention: ActivityNotificationsManager.shared.commentNewMention,
                                            activityNewFollower: ActivityNotificationsManager.shared.activityNewFollower,
                                            activityNewFollowRequest: ActivityNotificationsManager.shared.activityNewFollowRequest,
                                            activityNewCollaboration: ActivityNotificationsManager.shared.activityNewCollaboration,
                                            backgroundRefresh: ActivityNotificationsManager.shared.backgroundRefresh,
                                            liveActivityStartEndpointARN: ActivityNotificationsManager.shared.liveActivityStartEndpointARN)

        if deduplicateRegistration {
            guard lastRegisteredPushInformation != pushInfo else { return }
            lastRegisteredPushInformation = pushInfo
        }

        let topicSync = syncTopics ? RemoteNotificationsManager.shared.syncTopics() : nil

        Task {
            do {
                let savedPushInformation = try await RemoteNotificationsManager.shared.savePushInformation(pushInfo, force: force)
                try await topicSync?.value
                await MainActor.run {
                    if savedPushInformation {
                        print("🎉 Push information was saved through remote notifications API.")
                    }
                    pushTokenReceiveAndUpdatedTransmitter.broadcast(nil)
                }
            } catch {
                await MainActor.run {
                    print("💀 Remote notifications upload Error: \(error)")
                    pushTokenReceiveAndUpdatedTransmitter.broadcast(error)
                }
            }
        }
    }

    private func removePushInformation(endpointARN: String) {
        Task {
            do {
                try await RemoteNotificationsManager.shared.removePushInformation(endpointARN: endpointARN)
                print("🎉 Push information was removed through remote notifications API.")
            } catch {
                print("💀 Remote notifications remove push information Error: \(error)")
            }
        }
    }

    private func endpointCustomUserData() -> String {
        return "\(UserManager.shared.currentUser?.slug ?? ""), \(endpointEnvironment()), \(Bundle.main.releaseVersionNumber!), \(Bundle.main.buildVersionNumber!)"
    }

    private func endpointEnvironment() -> String {
        return Bundle.main.isSimulator() ? "Simulator" : "App Store"
    }
}

// MARK: - Silent pushes

extension AppDelegate {
    /// Trakt tells Rippple's push server when the user starts or stops watching, or when their activity changes.
    /// The server relays it as a silent push: `type` names the event, and the Trakt API body rides along when
    /// it fits in a push.
    func application(_ application: UIApplication,
                     didReceiveRemoteNotification userInfo: [AnyHashable: Any],
                     fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void) {
        guard ActivityNotificationsManager.shared.backgroundRefresh,
              SessionManager.shared.isLoggedIn,
              let type = userInfo["type"] as? String else {
            completionHandler(.noData)
            return
        }

        switch type {
        case "watching.started", "watching.stopped":
            // The pushed item has no extended info, which the watching views need. And a stop can arrive after
            // the start of what is watched next, so neither is applied as is.
            WatchingManager.shared.refreshWatching()
        case "activities.updated":
            if let lastActivities = pushedLastActivities(in: userInfo) {
                TraktStatusCheckManager.shared.apply(pushedLastActivities: lastActivities)
            } else {
                TraktStatusCheckManager.shared.refresh()
            }
        default:
            completionHandler(.noData)
            return
        }

        // In the background, iOS suspends the app again once the handler is called: the requests started above
        // need a moment to finish first.
        let delay: TimeInterval = application.applicationState == .background ? 10 : 0
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            completionHandler(.newData)
        }
    }

    private func pushedLastActivities(in userInfo: [AnyHashable: Any]) -> LastActivities? {
        guard let body = userInfo["last_activities"], JSONSerialization.isValidJSONObject(body),
              let data = try? JSONSerialization.data(withJSONObject: body) else { return nil }
        return try? TraktAPIProvider.decoder.decode(LastActivities.self, from: data)
    }
}

extension Bundle {
    func isSimulator() -> Bool {
        #if targetEnvironment(simulator)
        return true
        #else
        return false
        #endif
    }
}

extension AppDelegate {
    #if targetEnvironment(macCatalyst)
    func applicationWillTerminate(_ application: UIApplication) {
        if #available(macCatalyst 27.3, *) {
            LiveActivityManager.shared.stopActivityBeforeQuitting()
        }
    }
    #endif

    func registerForPushNotifications() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge, .providesAppNotificationSettings]) { granted, _ in
            print("Permission granted: \(granted)")

            // Silent pushes and Live Activity starts only need the device token: iOS delivers them to someone
            // who refused visible notifications.
            DispatchQueue.main.async {
                UIApplication.shared.registerForRemoteNotifications()
            }
        }
    }
}

extension UIView {
    #if targetEnvironment(macCatalyst)
    @objc(_focusRingType)
    var focusRingType: UInt {
        return 1 // NSFocusRingTypeNone
    }
    #endif
}

extension AppDelegate {
    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        print("canPerformAction \(action)")
        if UIApplication.shared.isModalDisplayed() { return false }
        if action == #selector(find(_:)) { return true }
        if action == #selector(refreshAll(_:)) { return true }
        return false
    }

    @objc private func refreshAll(_ sender: UIKeyCommand) {
        commandTransmitter.broadcast(sender)
    }

    override func find(_ sender: Any?) {
        ShortcutManager.shared.shouldHandle(shortcut: ShortcutManager.shared.searchAndKeyboardShortcutItem)
        if SessionManager.shared.isLoggedIn,
           DeeplinkManager.shared.shouldOpenDeeplink() {
            UIApplication.shared.switchToDeeplink()
        }
    }
}

@MainActor
private final class BackgroundRefresh {
    private var task: BGTask?
    private var cleanupTask: Task<Void, Never>?
    private var rebuildNotificationsTask: Task<Void, Never>?
    private var remainingRefreshes = 3
    private var refreshSucceeded = true

    init(task: BGTask) {
        self.task = task
    }

    func start() {
        NotificationRebuildLog.shared.backgroundRefreshStarted()
        task?.expirationHandler = { [weak self] in
            DispatchQueue.main.async { [weak self] in
                guard let self = self, self.task != nil else { return }
                NotificationRebuildLog.shared.record(NotificationRebuildRun(scheduler: "Background Refresh", note: "Ran out of time before every rebuild finished"))
                self.finish(success: false)
            }
        }

        cleanupTask = Task { [weak self] in
            guard let self = self else { return }
            if #available(macCatalyst 27.3, *) {
                await LiveActivityManager.shared.stopActivityIfNeeded()
            }
            guard self.task != nil else { return }

            guard SessionManager.shared.isLoggedIn else {
                self.finish(success: true)
                return
            }

            WatchlistManager.shared.refreshForBackgroundTask { [weak self] success in
                DispatchQueue.main.async { [weak self] in
                    guard let self = self else { return }
                    self.refreshCompleted(success: success)
                }
            }
            MovieToWatchManager.shared.refreshForBackgroundTask { [weak self] success in
                DispatchQueue.main.async { [weak self] in
                    guard let self = self else { return }
                    self.refreshCompleted(success: success)
                }
            }
            EpisodeToWatchManager.shared.refreshForBackgroundTask { [weak self] success in
                DispatchQueue.main.async { [weak self] in
                    guard let self = self else { return }
                    self.refreshCompleted(success: success)
                }
            }
        }
    }

    private func refreshCompleted(success: Bool) {
        guard task != nil else { return }
        refreshSucceeded = refreshSucceeded && success
        remainingRefreshes -= 1
        if remainingRefreshes == 0 {
            rebuildNotificationsThenFinish()
        }
    }

    private func rebuildNotificationsThenFinish() {
        rebuildNotificationsTask = Task { @MainActor [weak self] in
            async let episodes: Void = EpisodeNotificationsManager.shared.rebuildForBackgroundRefresh()
            async let movies: Void = MovieNotificationsManager.shared.rebuildForBackgroundRefresh()
            async let dvdMovies: Void = DVDMovieNotificationsManager.shared.rebuildForBackgroundRefresh()
            async let streamingMovies: Void = StreamingMovieNotificationsManager.shared.rebuildForBackgroundRefresh()
            async let anticipated: Void = AnticipatedNotificationsManager.shared.rebuildForBackgroundRefresh()
            _ = await(episodes, movies, dvdMovies, streamingMovies, anticipated)

            guard let self = self, Task.isCancelled == false else { return }
            self.finish(success: self.refreshSucceeded)
        }
    }

    private func finish(success: Bool) {
        guard let task = task else { return }
        self.task = nil
        task.expirationHandler = nil
        cleanupTask?.cancel()
        cleanupTask = nil
        rebuildNotificationsTask?.cancel()
        rebuildNotificationsTask = nil
        NotificationRebuildLog.shared.backgroundRefreshFinished()
        AppManager.shared.scheduleNewBackgroundRefresh()
        task.setTaskCompleted(success: success)
    }
}

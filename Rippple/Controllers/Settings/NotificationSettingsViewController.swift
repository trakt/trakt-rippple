//
//  NotificationSettingsViewController.swift
//  Rippple
//
//  Created by Kevin Cador on 28/05/2020.
//  Copyright © Trakt. All rights reserved.
//

import ActivityKit
import Receiver
import SwiftUI
import UIKit
import UserNotifications

enum NotificationSettingsUpdate {
    case changed
    case forced
}

let (onNotificationsSettingsChangedTransmitter, onNotificationsSettingsChangedReceiver) = Receiver<NotificationSettingsUpdate>.make(with: .hot)

struct NotificationSettingsView: View {
    var onTroubleshoot: () -> Void = {}
    var onSettingChanged: () -> Void = {}

    @State private var values = NotificationSetting.currentValues()

    var body: some View {
        RipppleForm {
            NotificationsAboutSection(onTroubleshoot: onTroubleshoot)

            toggleSection(title: String(localized: "📢 Rippple Updates"),
                          footer: String(localized: "Get a notification when Rippple is updated or when a new Weekly post is available. Blog posts includes Rippple Weekly Tracker. Delivered by realtime push notifications."),
                          settings: [.appUpdate, .blogPost])

            toggleSection(title: String(localized: "🔔 Check-in"),
                          footer: String(localized: "Get a notification when checking in a movie that includes during or after-credits stinger."),
                          settings: [.stingerAlert])

            toggleSection(title: String(localized: "🔔 Anticipated"),
                          footer: String(localized: "Get a notification when a Movie or Show was Anticipated and is released. Scheduled locally on this device."),
                          settings: [.anticipatedMovie, .anticipatedShow])

            toggleSection(title: String(localized: "📢 Trending"),
                          footer: String(localized: "Get a notification when a Movie or Show becomes trending. Delivered by realtime push notifications."),
                          settings: [.trendingMovie, .trendingShow])

            toggleSection(title: String(localized: "✨ Smart Episode Releases"),
                          settings: [.groupEpisodes, .reduceBasedOnProgress, .postponeNighttimeNotifications])

            toggleSection(title: String(localized: "🔔 Watchlist"),
                          footer: String(localized: "Manual release notifications are scheduled locally on this device."),
                          settings: [.watchlistMovieRelease,
                                     .watchlistDVDMovieRelease,
                                     .watchlistStreamingMovieRelease,
                                     .watchlistShowPremiere,
                                     .watchlistSeasonPremiere,
                                     .watchlistShowFinale,
                                     .watchlistSeasonFinale,
                                     .watchlistEpisodeRelease])

            toggleSection(title: String(localized: "🔔 To Watch"),
                          footer: String(localized: "Manual release notifications are scheduled locally on this device."),
                          settings: [.toWatchMovieRelease,
                                     .toWatchDVDMovieRelease,
                                     .toWatchStreamingMovieRelease,
                                     .toWatchShowPremiere,
                                     .toWatchSeasonPremiere,
                                     .toWatchShowFinale,
                                     .toWatchSeasonFinale,
                                     .toWatchEpisodeRelease])

            toggleSection(title: String(localized: "📢 Comments"),
                          footer: String(localized: "Delivered by realtime push notifications."),
                          settings: [.commentNewLike, .commentNewReply, .commentNewMention])

            toggleSection(title: String(localized: "📢 Activity"),
                          footer: String(localized: "Delivered by realtime push notifications."),
                          settings: [.activityNewFollower, .activityNewFollowRequest, .activityNewCollaboration])

            toggleSection(title: String(localized: "🔄 Trakt Sync"),
                          footer: String(localized: "Keeps what you're watching and your Trakt activity up to date right away, even when Rippple is in the background. Delivered by silent push notifications: nothing is shown."),
                          settings: [.backgroundRefresh])

            toggleSection(title: String(localized: "🔔 Widgets"),
                          footer: String(localized: "Get progress and success notifications for widget actions. Failures are always reported so you can open Rippple to try again. Delivered locally on this device."),
                          settings: [.widgetActionUpdates])

            toggleSection(title: String(localized: "🖼️ Artwork"),
                          footer: String(localized: "Show the artwork of the movie or show in its notifications."),
                          settings: [.attachArtwork])
        }
        .navigationTitle("Notifications")
        .onAppear {
            values = NotificationSetting.currentValues()
        }
    }

    private func toggleSection(title: String, footer: String? = nil, settings: [NotificationSetting]) -> some View {
        Section {
            ForEach(settings) { setting in
                Toggle(isOn: binding(for: setting)) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(setting.title)
                        if let subtitle = setting.subtitle {
                            Text(subtitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        } header: {
            Text(title)
        } footer: {
            if let footer = footer {
                Text(footer)
            }
        }
    }

    private func binding(for setting: NotificationSetting) -> Binding<Bool> {
        Binding {
            values[setting, default: setting.isOn]
        } set: { newValue in
            values[setting] = newValue
            setting.isOn = newValue
            onSettingChanged()
        }
    }
}

/// What the person gets from Rippple with the iOS settings they have right now. Read again when the app comes
/// back to the front, which is when they return from iOS Settings.
private struct NotificationsAboutSection: View {
    let onTroubleshoot: () -> Void

    @State private var alertsStatus: UNAuthorizationStatus?
    @State private var backgroundRefreshIsOn = UIApplication.shared.backgroundRefreshStatus == .available
    @State private var liveActivitiesAreOn = NotificationsAboutSection.liveActivitiesAreOn

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                Text("\(Image(systemName: "bell.badge")) About Notifications")
                    .font(.headline)

                Text("With your current iOS settings:")
                    .foregroundStyle(.secondary)

                if let alertsStatus = alertsStatus {
                    alertsRow(for: alertsStatus)
                }
                row(isOn: backgroundRefreshIsOn,
                    on: "**Background refresh** is on. Rippple stays in sync with Trakt, with or without alerts.",
                    off: "**Background refresh** is off. Rippple syncs when you open it.")
                #if targetEnvironment(macCatalyst)
                if #available(macCatalyst 27.3, *) {
                    row(isOn: liveActivitiesAreOn,
                        on: "**Live Activities** are on. One starts when you start watching.",
                        off: "**Live Activities** are off. Nothing shows in your menu bar.")
                }
                #else
                row(isOn: liveActivitiesAreOn,
                    on: "**Live Activities** are on. One starts when you start watching.",
                    off: "**Live Activities** are off. Nothing shows on your Lock Screen.")
                #endif
            }
            .padding(.vertical, 2)

            Button(action: onTroubleshoot) {
                HStack {
                    Text("Troubleshoot Notifications")
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
            }
            .foregroundStyle(.primary)
        }
        .onAppear(perform: refresh)
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            refresh()
        }
    }

    @ViewBuilder
    private func alertsRow(for status: UNAuthorizationStatus) -> some View {
        switch status {
        case .notDetermined:
            row(isOn: false, on: "", off: "**Alerts** aren't set yet. iOS asks once you're signed in.")
        case .denied:
            row(isOn: false, on: "", off: "**Alerts** are off. Rippple stays quiet.")
        default:
            row(isOn: true, on: "**Alerts** are on. Rippple can notify you.", off: "")
        }
    }

    private func row(isOn: Bool, on: LocalizedStringKey, off: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: isOn ? "checkmark.circle.fill" : "xmark.circle.fill")
                .foregroundStyle(isOn ? Color.green : Color.secondary)
            Text(isOn ? on : off)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.subheadline)
    }

    private func refresh() {
        backgroundRefreshIsOn = UIApplication.shared.backgroundRefreshStatus == .available
        liveActivitiesAreOn = NotificationsAboutSection.liveActivitiesAreOn
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            DispatchQueue.main.async {
                alertsStatus = settings.authorizationStatus
            }
        }
    }

    private static var liveActivitiesAreOn: Bool {
        guard #available(macCatalyst 27.3, *) else { return false }
        return ActivityAuthorizationInfo().areActivitiesEnabled
    }
}

private enum NotificationSetting: CaseIterable, Hashable, Identifiable {
    case appUpdate
    case blogPost
    case stingerAlert
    case anticipatedMovie
    case anticipatedShow
    case trendingMovie
    case trendingShow
    case groupEpisodes
    case reduceBasedOnProgress
    case postponeNighttimeNotifications
    case watchlistMovieRelease
    case watchlistDVDMovieRelease
    case watchlistStreamingMovieRelease
    case watchlistShowPremiere
    case watchlistSeasonPremiere
    case watchlistShowFinale
    case watchlistSeasonFinale
    case watchlistEpisodeRelease
    case toWatchMovieRelease
    case toWatchDVDMovieRelease
    case toWatchStreamingMovieRelease
    case toWatchShowPremiere
    case toWatchSeasonPremiere
    case toWatchShowFinale
    case toWatchSeasonFinale
    case toWatchEpisodeRelease
    case commentNewLike
    case commentNewReply
    case commentNewMention
    case activityNewFollower
    case activityNewFollowRequest
    case activityNewCollaboration
    case backgroundRefresh
    case widgetActionUpdates
    case attachArtwork

    var id: Self {
        self
    }

    var title: String {
        switch self {
        case .appUpdate:
            return String(localized: "App Update")
        case .blogPost:
            return String(localized: "New Weekly Post")
        case .stingerAlert:
            return String(localized: "Credits Stinger Alert")
        case .anticipatedMovie:
            return String(localized: "Anticipated Movie")
        case .anticipatedShow:
            return String(localized: "Anticipated Show")
        case .trendingMovie:
            return String(localized: "Trending Movie")
        case .trendingShow:
            return String(localized: "Trending Show")
        case .groupEpisodes:
            return String(localized: "Group Binge Releases")
        case .reduceBasedOnProgress:
            return String(localized: "Reduce Based on Progress")
        case .postponeNighttimeNotifications:
            return String(localized: "Postpone Nighttime Notifications")
        case .watchlistMovieRelease, .toWatchMovieRelease:
            return String(localized: "Movie Released")
        case .watchlistDVDMovieRelease, .toWatchDVDMovieRelease:
            return String(localized: "Movie DVD & Blu-Ray Released")
        case .watchlistStreamingMovieRelease, .toWatchStreamingMovieRelease:
            return String(localized: "Movie Streaming Released")
        case .watchlistShowPremiere, .toWatchShowPremiere:
            return String(localized: "TV show Premiere")
        case .watchlistSeasonPremiere, .toWatchSeasonPremiere:
            return String(localized: "Season Premiere")
        case .watchlistShowFinale, .toWatchShowFinale:
            return String(localized: "TV show Finale")
        case .watchlistSeasonFinale, .toWatchSeasonFinale:
            return String(localized: "Season Finale")
        case .watchlistEpisodeRelease, .toWatchEpisodeRelease:
            return String(localized: "Episode Released")
        case .commentNewLike:
            return String(localized: "New Reaction")
        case .commentNewReply:
            return String(localized: "New Reply")
        case .commentNewMention:
            return String(localized: "New Mention")
        case .activityNewFollower:
            return String(localized: "New Follower")
        case .activityNewFollowRequest:
            return String(localized: "New Follow Request")
        case .activityNewCollaboration:
            return String(localized: "New List Collaboration Invite")
        case .backgroundRefresh:
            return String(localized: "Background Refresh")
        case .widgetActionUpdates:
            return String(localized: "Widget Action Notifications")
        case .attachArtwork:
            return String(localized: "Attach Artwork")
        }
    }

    var subtitle: String? {
        switch self {
        case .groupEpisodes:
            return String(localized: "Group episodes from the same show that air at the same time into one notification.")
        case .reduceBasedOnProgress:
            return String(localized: "Only get regular episode notifications when you're caught up with the show.")
        case .postponeNighttimeNotifications:
            return String(localized: "Deliver at 9 AM for episodes airing between midnight and 9 AM.")
        default:
            return nil
        }
    }

    var isOn: Bool {
        get {
            switch self {
            case .appUpdate:
                return ManualRemoteNotificationsManager.shared.appUpdate
            case .blogPost:
                return ManualRemoteNotificationsManager.shared.blogPost
            case .stingerAlert:
                return UserDefaults.standard.bool(forKey: "Stinger.alert.type")
            case .anticipatedMovie:
                return AnticipatedNotificationsManager.shared.anticipatedMovies
            case .anticipatedShow:
                return AnticipatedNotificationsManager.shared.anticipatedShows
            case .trendingMovie:
                return TrendingNotificationsManager.shared.trendingMovies
            case .trendingShow:
                return TrendingNotificationsManager.shared.trendingShows
            case .groupEpisodes:
                return EpisodeNotificationsManager.shared.groupEpisodes
            case .reduceBasedOnProgress:
                return EpisodeNotificationsManager.shared.reduceBasedOnProgress
            case .postponeNighttimeNotifications:
                return EpisodeNotificationsManager.shared.postponeNighttimeNotifications
            case .watchlistMovieRelease:
                return MovieNotificationsManager.shared.watchlistMovieRelease
            case .watchlistDVDMovieRelease:
                return DVDMovieNotificationsManager.shared.watchlistMovieRelease
            case .watchlistStreamingMovieRelease:
                return StreamingMovieNotificationsManager.shared.watchlistMovieRelease
            case .watchlistShowPremiere:
                return EpisodeNotificationsManager.shared.watchlistShowPremiere
            case .watchlistSeasonPremiere:
                return EpisodeNotificationsManager.shared.watchlistSeasonPremiere
            case .watchlistShowFinale:
                return EpisodeNotificationsManager.shared.watchlistShowFinale
            case .watchlistSeasonFinale:
                return EpisodeNotificationsManager.shared.watchlistSeasonFinale
            case .watchlistEpisodeRelease:
                return EpisodeNotificationsManager.shared.watchlistEpisodeRelease
            case .toWatchMovieRelease:
                return MovieNotificationsManager.shared.toWatchMovieRelease
            case .toWatchDVDMovieRelease:
                return DVDMovieNotificationsManager.shared.toWatchMovieRelease
            case .toWatchStreamingMovieRelease:
                return StreamingMovieNotificationsManager.shared.toWatchMovieRelease
            case .toWatchShowPremiere:
                return EpisodeNotificationsManager.shared.toWatchShowPremiere
            case .toWatchSeasonPremiere:
                return EpisodeNotificationsManager.shared.toWatchSeasonPremiere
            case .toWatchShowFinale:
                return EpisodeNotificationsManager.shared.toWatchShowFinale
            case .toWatchSeasonFinale:
                return EpisodeNotificationsManager.shared.toWatchSeasonFinale
            case .toWatchEpisodeRelease:
                return EpisodeNotificationsManager.shared.toWatchEpisodeRelease
            case .commentNewLike:
                return ActivityNotificationsManager.shared.commentNewLikes
            case .commentNewReply:
                return ActivityNotificationsManager.shared.commentNewReply
            case .commentNewMention:
                return ActivityNotificationsManager.shared.commentNewMention
            case .activityNewFollower:
                return ActivityNotificationsManager.shared.activityNewFollower
            case .activityNewFollowRequest:
                return ActivityNotificationsManager.shared.activityNewFollowRequest
            case .activityNewCollaboration:
                return ActivityNotificationsManager.shared.activityNewCollaboration
            case .backgroundRefresh:
                return ActivityNotificationsManager.shared.backgroundRefresh
            case .widgetActionUpdates:
                return WidgetIntentNotificationsManager.shared.notificationsEnabled
            case .attachArtwork:
                return NotificationArtwork.isEnabled
            }
        }
        nonmutating set {
            switch self {
            case .appUpdate:
                ManualRemoteNotificationsManager.shared.appUpdate = newValue
            case .blogPost:
                ManualRemoteNotificationsManager.shared.blogPost = newValue
            case .stingerAlert:
                UserDefaults.standard.set(newValue, forKey: "Stinger.alert.type")
                UserDefaults.standard.synchronize()
            case .anticipatedMovie:
                AnticipatedNotificationsManager.shared.anticipatedMovies = newValue
            case .anticipatedShow:
                AnticipatedNotificationsManager.shared.anticipatedShows = newValue
            case .trendingMovie:
                TrendingNotificationsManager.shared.trendingMovies = newValue
            case .trendingShow:
                TrendingNotificationsManager.shared.trendingShows = newValue
            case .groupEpisodes:
                EpisodeNotificationsManager.shared.groupEpisodes = newValue
            case .reduceBasedOnProgress:
                EpisodeNotificationsManager.shared.reduceBasedOnProgress = newValue
            case .postponeNighttimeNotifications:
                EpisodeNotificationsManager.shared.postponeNighttimeNotifications = newValue
            case .watchlistMovieRelease:
                MovieNotificationsManager.shared.watchlistMovieRelease = newValue
            case .watchlistDVDMovieRelease:
                DVDMovieNotificationsManager.shared.watchlistMovieRelease = newValue
            case .watchlistStreamingMovieRelease:
                StreamingMovieNotificationsManager.shared.watchlistMovieRelease = newValue
            case .watchlistShowPremiere:
                EpisodeNotificationsManager.shared.watchlistShowPremiere = newValue
            case .watchlistSeasonPremiere:
                EpisodeNotificationsManager.shared.watchlistSeasonPremiere = newValue
            case .watchlistShowFinale:
                EpisodeNotificationsManager.shared.watchlistShowFinale = newValue
            case .watchlistSeasonFinale:
                EpisodeNotificationsManager.shared.watchlistSeasonFinale = newValue
            case .watchlistEpisodeRelease:
                EpisodeNotificationsManager.shared.watchlistEpisodeRelease = newValue
            case .toWatchMovieRelease:
                MovieNotificationsManager.shared.toWatchMovieRelease = newValue
            case .toWatchDVDMovieRelease:
                DVDMovieNotificationsManager.shared.toWatchMovieRelease = newValue
            case .toWatchStreamingMovieRelease:
                StreamingMovieNotificationsManager.shared.toWatchMovieRelease = newValue
            case .toWatchShowPremiere:
                EpisodeNotificationsManager.shared.toWatchShowPremiere = newValue
            case .toWatchSeasonPremiere:
                EpisodeNotificationsManager.shared.toWatchSeasonPremiere = newValue
            case .toWatchShowFinale:
                EpisodeNotificationsManager.shared.toWatchShowFinale = newValue
            case .toWatchSeasonFinale:
                EpisodeNotificationsManager.shared.toWatchSeasonFinale = newValue
            case .toWatchEpisodeRelease:
                EpisodeNotificationsManager.shared.toWatchEpisodeRelease = newValue
            case .commentNewLike:
                ActivityNotificationsManager.shared.commentNewLikes = newValue
            case .commentNewReply:
                ActivityNotificationsManager.shared.commentNewReply = newValue
            case .commentNewMention:
                ActivityNotificationsManager.shared.commentNewMention = newValue
            case .activityNewFollower:
                ActivityNotificationsManager.shared.activityNewFollower = newValue
            case .activityNewFollowRequest:
                ActivityNotificationsManager.shared.activityNewFollowRequest = newValue
            case .activityNewCollaboration:
                ActivityNotificationsManager.shared.activityNewCollaboration = newValue
            case .backgroundRefresh:
                ActivityNotificationsManager.shared.backgroundRefresh = newValue
            case .widgetActionUpdates:
                WidgetIntentNotificationsManager.shared.notificationsEnabled = newValue
            case .attachArtwork:
                NotificationArtwork.isEnabled = newValue
            }
        }
    }

    static func currentValues() -> [NotificationSetting: Bool] {
        Dictionary(uniqueKeysWithValues: allCases.map { ($0, $0.isOn) })
    }
}

final class NotificationSettingsViewController: RipppleHostingController<NotificationSettingsView> {
    private let disposeBag = DisposeBag()
    private lazy var uploadSettingsBarButtonItem = UIBarButtonItem(image: UIImage(systemName: "checkmark"),
                                                                   style: .plain,
                                                                   target: self,
                                                                   action: #selector(forceUploadSettings))
    private var lastTransmittedSettings = NotificationSetting.currentValues()
    private var isAwaitingForcedUploadResult = false

    private var hasPendingSettingsChanges: Bool {
        NotificationSetting.currentValues() != lastTransmittedSettings
    }

    init() {
        super.init(rootView: NotificationSettingsView())
        configureRootView()
        setupApplicationLifecycleListener()
    }

    @objc dynamic required init?(coder aDecoder: NSCoder) {
        super.init(coder: aDecoder, rootView: NotificationSettingsView())
        configureRootView()
        setupApplicationLifecycleListener()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        transmitChangedSettingsIfNeeded()
    }

    private func configureRootView() {
        setRootView(NotificationSettingsView(onTroubleshoot: { [weak self] in
            guard let self = self else { return }
            self.showTroubleshooting()
        }, onSettingChanged: { [weak self] in
            guard let self = self else { return }
            self.updateUploadSettingsButton()
        }))

        navigationItem.rightBarButtonItem = uploadSettingsBarButtonItem
        updateUploadSettingsButton()
    }

    private func setupApplicationLifecycleListener() {
        applicationLifecycleReceiver.listen { [weak self] applicationLifecycle in
            guard let self = self else { return }
            guard case .didEnterBackground = applicationLifecycle else { return }
            self.transmitChangedSettingsIfNeeded()
        }.disposed(by: disposeBag)

        pushTokenReceiveAndUpdatedReceiver.listen { [weak self] error in
            DispatchQueue.main.async {
                guard let self = self, self.isAwaitingForcedUploadResult else { return }
                self.isAwaitingForcedUploadResult = false
                if let error = error {
                    SwiftMessages.show(message: String(localized: "😓 Notification settings upload failed"), style: .error(error))
                } else {
                    SwiftMessages.show(message: String(localized: "✅ Notification settings uploaded"))
                }
            }
        }.disposed(by: disposeBag)
    }

    private func transmitChangedSettingsIfNeeded() {
        guard hasPendingSettingsChanges else { return }
        lastTransmittedSettings = NotificationSetting.currentValues()
        updateUploadSettingsButton()
        onNotificationsSettingsChangedTransmitter.broadcast(.changed)
    }

    @objc private func forceUploadSettings() {
        lastTransmittedSettings = NotificationSetting.currentValues()
        updateUploadSettingsButton()

        // The remote upload only runs when push is configured and this device has an endpoint;
        // otherwise nothing would answer and the user would see no feedback.
        let canUploadRemotely = RemoteNotificationsManager.shared.isConfigured
            && SessionManager.shared.isLoggedIn
            && UserDefaults.standard.string(forKey: "Rippple.endpointArnForSNS") != nil
        if canUploadRemotely {
            isAwaitingForcedUploadResult = true
            SwiftMessages.show(message: String(localized: "Uploading Notification Settings..."), style: .loading)
        } else {
            SwiftMessages.show(message: String(localized: "Push notifications aren't registered yet. See Troubleshoot Notifications."), style: .standout)
        }

        onNotificationsSettingsChangedTransmitter.broadcast(.forced)
    }

    private func updateUploadSettingsButton() {
        uploadSettingsBarButtonItem.style = hasPendingSettingsChanges ? .prominent : .plain
        uploadSettingsBarButtonItem.accessibilityLabel = hasPendingSettingsChanges ? String(localized: "Upload Changed Notification Settings") : String(localized: "Upload Notification Settings")
    }

    private func showTroubleshooting() {
        guard let controller = storyboard?.instantiateViewController(withIdentifier: "notificationsTroubleshoot") else { return }
        navigationController?.pushViewController(controller, animated: true)
    }
}

#if DEBUG
#Preview("Notifications Settings") {
    NavigationStack {
        NotificationSettingsView()
    }
}
#endif

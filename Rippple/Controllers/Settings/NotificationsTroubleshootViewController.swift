//
//  NotificationsTroubleshootViewController.swift
//  Rippple
//
//  Created by Kevin Cador on 11/06/2020.
//  Copyright © Trakt. All rights reserved.
//

import Combine
import Receiver
import SwiftUI
import UIKit
import UserNotifications

struct NotificationsTroubleshootView: View {
    var onShowPendingNotifications: () -> Void = {}
    var onShowRebuildLog: () -> Void = {}

    @StateObject private var viewModel = NotificationsTroubleshootViewModel()

    var body: some View {
        RipppleForm {
            Section {
                TroubleshootStatusRow(title: String(localized: "Rippple Settings"),
                                      status: viewModel.appSettingsStatus)
                TroubleshootStatusRow(title: String(localized: "Device Settings"),
                                      status: viewModel.deviceSettingsStatus)
                TroubleshootStatusRow(title: String(localized: "Token Registration"),
                                      status: viewModel.tokenRegistrationStatus)
                TroubleshootStatusRow(title: String(localized: "Push API"),
                                      status: viewModel.pushAPIStatus,
                                      waitingSystemImageName: "arrow.clockwise.circle",
                                      actionAccessibilityLabel: String(localized: "Repair mismatched server push data")) {
                    viewModel.repairServerPushDataIfNeeded()
                }
                TroubleshootStatusRow(title: String(localized: "Test Notification"),
                                      status: viewModel.testNotificationStatus,
                                      waitingSystemImageName: "paperplane",
                                      actionAccessibilityLabel: String(localized: "Send test notification")) {
                    viewModel.sendTestNotification()
                }
            } header: {
                Text("Status")
            } footer: {
                Text("Make sure you're not in a Focus mode that can \"hide\" Rippple's notifications.")
            }

            Section("Push Identifiers") {
                ForEach(viewModel.remoteNotificationsDebugItems) { item in
                    RemoteNotificationsDebugItemCell(item: item)
                }
            }

            Section {
                ForEach(viewModel.pushDataDebugItems) { item in
                    PushDataDebugItemCell(item: item)
                }
            } header: {
                Text("Push Data")
            } footer: {
                Text("Compares this device's registration values with the values currently stored by the push API. Tap Push API to repair mismatches.")
            }

            Section {
                TroubleshootNavigationRow(title: String(localized: "Pending Notifications"), action: onShowPendingNotifications)
                TroubleshootNavigationRow(title: String(localized: "Rebuild Log"), action: onShowRebuildLog)
            } header: {
                Text("Scheduled Notifications")
            } footer: {
                Text("The local notifications waiting on this device, and what each rebuild added, skipped and removed.")
            }
        }
        .navigationTitle("Troubleshooting")
        .onAppear {
            viewModel.viewAppeared()
        }
        .onDisappear {
            viewModel.viewDisappeared()
        }
    }
}

final class NotificationsTroubleshootViewController: RipppleHostingController<NotificationsTroubleshootView> {
    init() {
        super.init(rootView: NotificationsTroubleshootView())
        title = String(localized: "Troubleshooting")
    }

    @objc dynamic required init?(coder aDecoder: NSCoder) {
        super.init(coder: aDecoder, rootView: NotificationsTroubleshootView())
        title = String(localized: "Troubleshooting")
    }

    private lazy var iOSSettingsBarButtonItem: UIBarButtonItem = {
        let item = UIBarButtonItem(image: UIImage(systemName: "gear"),
                                   style: .plain,
                                   target: self,
                                   action: #selector(openIOSSettings))
        item.accessibilityLabel = String(localized: "Open iOS Notification Settings")
        return item
    }()

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.rightBarButtonItem = iOSSettingsBarButtonItem
        setRootView(NotificationsTroubleshootView(onShowPendingNotifications: { [weak self] in
            guard let self = self else { return }
            self.showPendingNotifications()
        }, onShowRebuildLog: { [weak self] in
            guard let self = self else { return }
            self.showRebuildLog()
        }))
    }

    @objc private func openIOSSettings() {
        guard let url = URL(string: UIApplication.openNotificationSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }

    private func showPendingNotifications() {
        let controller = RipppleHostingController(rootView: PendingNotificationsView())
        controller.title = String(localized: "Pending Notifications")
        navigationController?.pushViewController(controller, animated: true)
    }

    private func showRebuildLog() {
        let controller = RipppleHostingController(rootView: NotificationRebuildLogView())
        controller.title = String(localized: "Rebuild Log")
        navigationController?.pushViewController(controller, animated: true)
    }
}

private final class NotificationsTroubleshootViewModel: ObservableObject {
    @Published private(set) var appSettingsStatus: TroubleshootStatus = .waiting
    @Published private(set) var deviceSettingsStatus: TroubleshootStatus = .waiting
    @Published private(set) var tokenRegistrationStatus: TroubleshootStatus = .waiting
    @Published private(set) var pushAPIStatus: TroubleshootStatus = .waiting
    @Published private(set) var testNotificationStatus: TroubleshootStatus = .waiting
    @Published private(set) var remoteNotificationsDebugItems = [RemoteNotificationsDebugItem]()
    @Published private(set) var pushDataDebugItems = [PushDataDebugItem]()

    private let disposeBag = DisposeBag()
    private let testNotificationIdentifier = "TestNotification"
    private var remoteNotificationsPushInProgress = false
    private var remoteNotificationsPushCompleted = false
    private var shouldSendTestNotificationAfterRemotePush = false
    private var isVisible = false
    private var didRunInitialChecks = false
    private var serverPushInformation: PushInformationModel?
    private var testNotificationTimer: Timer?

    init() {
        setupReceivers()
        refreshRemoteNotificationsDebugItems()
        refreshPushDataDebugItems()
    }

    deinit {
        testNotificationTimer?.invalidate()
    }

    func viewAppeared() {
        isVisible = true
        refreshAppSettingsStatus()
        refreshNotificationSettings()
        refreshRemoteNotificationsDebugItems()
        refreshPushDataDebugItems()

        guard didRunInitialChecks == false else { return }
        didRunInitialChecks = true
        refreshServerPushData()
    }

    func viewDisappeared() {
        isVisible = false
    }

    func sendTestNotification() {
        testNotificationTimer?.invalidate()
        testNotificationTimer = nil
        shouldSendTestNotificationAfterRemotePush = false
        testNotificationStatus = .running
        scheduleTestNotificationAfterRemotePushFinishes()
    }

    func repairServerPushDataIfNeeded() {
        refreshServerPushData(repairMismatch: true)
    }

    private func setupReceivers() {
        applicationLifecycleReceiver.listen { [weak self] applicationLifecycle in
            DispatchQueue.main.async {
                self?.handle(applicationLifecycle)
            }
        }.disposed(by: disposeBag)

        pushTokenReceiveAndUpdatedReceiver.listen { [weak self] error in
            DispatchQueue.main.async {
                self?.pushTokenDidUpdate(with: error)
            }
        }.disposed(by: disposeBag)

        remoteNotificationsEndpointUpdatedReceiver.hotOnly().listen { [weak self] _ in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.refreshRemoteNotificationsDebugItems()
                self.refreshPushDataDebugItems()
            }
        }.disposed(by: disposeBag)

        testPushReceiver.listen { [weak self] _ in
            DispatchQueue.main.async {
                self?.testNotificationWasReceived()
            }
        }.disposed(by: disposeBag)
    }

    private func handle(_ applicationLifecycle: ApplicationLifecycle) {
        switch applicationLifecycle {
        case .didFinishLaunching:
            break
        case .didBecomeActive:
            guard isVisible else { return }
            refreshTokenRegistrationStatus()
            refreshNotificationSettings()
        case .didEnterBackground:
            break
        }

        refreshRemoteNotificationsDebugItems()
    }

    private func refreshAppSettingsStatus() {
        appSettingsStatus = notificationsAllDisabled ? .failure : .success
    }

    private var notificationsAllDisabled: Bool {
        return MovieNotificationsManager.shared.toWatchMovieRelease == false &&
            MovieNotificationsManager.shared.watchlistMovieRelease == false &&
            DVDMovieNotificationsManager.shared.toWatchMovieRelease == false &&
            DVDMovieNotificationsManager.shared.watchlistMovieRelease == false &&
            StreamingMovieNotificationsManager.shared.toWatchMovieRelease == false &&
            StreamingMovieNotificationsManager.shared.watchlistMovieRelease == false &&
            EpisodeNotificationsManager.shared.watchlistShowPremiere == false &&
            EpisodeNotificationsManager.shared.watchlistEpisodeRelease == false &&
            EpisodeNotificationsManager.shared.watchlistSeasonPremiere == false &&
            EpisodeNotificationsManager.shared.watchlistShowFinale == false &&
            EpisodeNotificationsManager.shared.watchlistSeasonFinale == false &&
            EpisodeNotificationsManager.shared.toWatchShowPremiere == false &&
            EpisodeNotificationsManager.shared.toWatchEpisodeRelease == false &&
            EpisodeNotificationsManager.shared.toWatchSeasonPremiere == false &&
            EpisodeNotificationsManager.shared.toWatchShowFinale == false &&
            EpisodeNotificationsManager.shared.toWatchSeasonFinale == false &&
            ActivityNotificationsManager.shared.activityNewFollower == false &&
            ActivityNotificationsManager.shared.activityNewFollowRequest == false &&
            ActivityNotificationsManager.shared.activityNewCollaboration == false &&
            ActivityNotificationsManager.shared.commentNewLikes == false &&
            ActivityNotificationsManager.shared.commentNewMention == false &&
            ActivityNotificationsManager.shared.commentNewReply == false
    }

    private func refreshNotificationSettings() {
        UNUserNotificationCenter.current().getNotificationSettings { [weak self] settings in
            DispatchQueue.main.async {
                self?.apply(notificationSettings: settings)
            }
        }
    }

    private func apply(notificationSettings: UNNotificationSettings) {
        switch notificationSettings.authorizationStatus {
        case .notDetermined:
            deviceSettingsStatus = .warning
        case .denied:
            deviceSettingsStatus = .failure
            refreshTokenRegistrationStatus()
        case .authorized, .provisional, .ephemeral:
            deviceSettingsStatus = .success
            refreshTokenRegistrationStatus()
        @unknown default:
            deviceSettingsStatus = .warning
        }
    }

    private func pushTokenDidUpdate(with error: Error?) {
        tokenRegistrationStatus = error == nil ? .success : .failure
        refreshRemoteNotificationsDebugItems()
    }

    private func refreshTokenRegistrationStatus() {
        let token = UserDefaults.standard.string(forKey: "Rippple.pushToken")
        tokenRegistrationStatus = token?.isEmpty == false ? .success : .waiting
    }

    private func forcePushRemoteNotificationsData() {
        guard remoteNotificationsPushInProgress == false else { return }
        guard remoteNotificationsPushCompleted == false else {
            sendPendingTestNotificationAfterRemotePushIfNeeded()
            return
        }

        guard RemoteNotificationsManager.shared.isConfigured else {
            finishRemoteNotificationsPush(with: .failure("Remote notifications API is not configured for this build."),
                                          completed: false)
            return
        }

        guard let endpointARN = UserDefaults.standard.string(forKey: "Rippple.endpointArnForSNS") else {
            finishRemoteNotificationsPush(with: .failure("Missing SNS endpoint ARN. Waiting for endpoint registration to finish."),
                                          completed: false)
            return
        }

        guard UserDefaults.standard.string(forKey: "Rippple.pushToken") != nil else {
            finishRemoteNotificationsPush(with: .failure("Missing push token. Waiting for token registration to finish."),
                                          completed: false)
            return
        }

        guard let traktSlug = UserManager.shared.currentUser?.slug else {
            finishRemoteNotificationsPush(with: .failure("There is no signed-in Trakt user to push remote notification settings for."),
                                          completed: false)
            return
        }

        let customUserData = endpointCustomUserData()
        let pushInformation = currentPushInformation(endpointARN: endpointARN, traktSlug: traktSlug)

        remoteNotificationsPushInProgress = true
        updateRemoteNotificationsPushStatus(.running)
        let topicSync = RemoteNotificationsManager.shared.syncTopics()

        Task { [weak self] in
            do {
                try await RemoteNotificationsManager.shared.updateEndpoint(endpointARN: endpointARN,
                                                                           customUserData: customUserData)
                try await RemoteNotificationsManager.shared.savePushInformation(pushInformation, force: true)
                try await topicSync.value

                let message = String(localized: "Endpoint, push information, and topic subscriptions were pushed.")
                await MainActor.run { [self] in
                    self?.finishRemoteNotificationsPush(with: .success(message),
                                                        completed: true)
                    self?.refreshServerPushData()
                }
            } catch {
                await MainActor.run { [self] in
                    self?.finishRemoteNotificationsPush(with: .failure(error.localizedDescription),
                                                        completed: false)
                }
            }
        }
    }

    private func finishRemoteNotificationsPush(with status: RemoteNotificationsPushStatus, completed: Bool) {
        remoteNotificationsPushInProgress = false
        if completed {
            remoteNotificationsPushCompleted = true
        }
        updateRemoteNotificationsPushStatus(status)
        sendPendingTestNotificationAfterRemotePushIfNeeded()
    }

    private func updateRemoteNotificationsPushStatus(_ status: RemoteNotificationsPushStatus) {
        pushAPIStatus = status.troubleshootStatus
        refreshRemoteNotificationsDebugItems()
    }

    private func scheduleTestNotificationAfterRemotePushFinishes() {
        guard remoteNotificationsPushInProgress else {
            scheduleTestNotification()
            return
        }
        shouldSendTestNotificationAfterRemotePush = true
    }

    private func sendPendingTestNotificationAfterRemotePushIfNeeded() {
        guard shouldSendTestNotificationAfterRemotePush else { return }
        shouldSendTestNotificationAfterRemotePush = false
        scheduleTestNotification()
    }

    private func scheduleTestNotification() {
        let content = UNMutableNotificationContent()
        content.title = String(localized: "👍 You're good to go")
        content.body = String(localized: "This is what a notification from Rippple will look like. Okay, the next one should be about a comment, a movie, an episode or something like that. But you see the point, right?")

        let request = UNNotificationRequest(identifier: testNotificationIdentifier,
                                            content: content,
                                            trigger: nil)

        let notificationCenter = UNUserNotificationCenter.current()
        notificationCenter.removePendingNotificationRequests(withIdentifiers: [testNotificationIdentifier])
        notificationCenter.removeDeliveredNotifications(withIdentifiers: [testNotificationIdentifier])
        notificationCenter.add(request) { [weak self] error in
            DispatchQueue.main.async {
                guard let self = self else { return }
                if error != nil {
                    self.testNotificationStatus = .failure
                } else {
                    guard self.testNotificationStatus != .success else { return }
                    self.testNotificationTimer?.invalidate()
                    self.testNotificationTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: false) { [weak self] _ in
                        self?.validateTestNotificationDelivery()
                    }
                }
            }
        }
    }

    private func validateTestNotificationDelivery() {
        let notificationIdentifier = testNotificationIdentifier
        UNUserNotificationCenter.current().getDeliveredNotifications { [weak self] deliveredNotifications in
            let wasDelivered = deliveredNotifications.contains { $0.request.identifier == notificationIdentifier }
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.testNotificationTimer?.invalidate()
                self.testNotificationTimer = nil
                self.updateTestNotificationReceived(wasDelivered)
            }
        }
    }

    private func testNotificationWasReceived() {
        testNotificationTimer?.invalidate()
        testNotificationTimer = nil
        updateTestNotificationReceived(true)
        refreshRemoteNotificationsDebugItems()
    }

    private func updateTestNotificationReceived(_ testNotificationReceived: Bool?) {
        guard let testNotificationReceived = testNotificationReceived else {
            testNotificationStatus = .waiting
            return
        }
        testNotificationStatus = testNotificationReceived ? .success : .failure
    }

    private func refreshRemoteNotificationsDebugItems() {
        let endpoint = UserDefaults.standard.string(forKey: "Rippple.endpointArnForSNS")
        let token = UserDefaults.standard.string(forKey: "Rippple.pushToken")
        let liveActivityStartEndpoint = UserDefaults.standard.string(forKey: "LiveActivityManager.pushToStartEndpointARN")
        let liveActivityStartToken = UserDefaults.standard.string(forKey: "LiveActivityManager.pushToStartToken")

        remoteNotificationsDebugItems = [
            RemoteNotificationsDebugItem(subtitle: String(localized: "Endpoint ARN"),
                                         body: endpoint ?? "none",
                                         copyValue: endpoint),
            RemoteNotificationsDebugItem(subtitle: String(localized: "Push token"),
                                         body: token ?? "none",
                                         copyValue: token),
            RemoteNotificationsDebugItem(subtitle: String(localized: "Live Activity start endpoint ARN"),
                                         body: liveActivityStartEndpoint ?? "none",
                                         copyValue: liveActivityStartEndpoint),
            RemoteNotificationsDebugItem(subtitle: String(localized: "Live Activity start token"),
                                         body: liveActivityStartToken ?? "none",
                                         copyValue: liveActivityStartToken)
        ]
    }

    private func refreshServerPushData(repairMismatch: Bool = false) {
        guard RemoteNotificationsManager.shared.isConfigured,
              let endpointARN = UserDefaults.standard.string(forKey: "Rippple.endpointArnForSNS") else {
            pushAPIStatus = .blocked
            serverPushInformation = nil
            refreshPushDataDebugItems()
            return
        }

        pushAPIStatus = .running

        Task { [weak self] in
            do {
                let pushInformation = try await RemoteNotificationsManager.shared.pushInformation(endpointARN: endpointARN)
                await MainActor.run { [self] in
                    guard let self = self else { return }
                    self.serverPushInformation = pushInformation
                    self.finishServerPushDataRefresh(repairMismatch: repairMismatch)
                }
            } catch {
                await MainActor.run { [self] in
                    guard let self = self else { return }
                    self.serverPushInformation = nil
                    self.finishServerPushDataRefresh(serverError: error.localizedDescription,
                                                     repairMismatch: repairMismatch)
                }
            }
        }
    }

    private func finishServerPushDataRefresh(serverError: String? = nil, repairMismatch: Bool) {
        refreshPushDataDebugItems(serverError: serverError)
        let needsRepair = serverError != nil || pushDataDebugItems.contains(where: { !$0.valuesMatch })
        pushAPIStatus = needsRepair ? .retry : .success
        guard repairMismatch, needsRepair else { return }
        remoteNotificationsPushCompleted = false
        forcePushRemoteNotificationsData()
    }

    private func refreshPushDataDebugItems(serverError: String? = nil) {
        guard let endpointARN = UserDefaults.standard.string(forKey: "Rippple.endpointArnForSNS"),
              let traktSlug = UserManager.shared.currentUser?.slug else {
            pushDataDebugItems = []
            return
        }

        let local = currentPushInformation(endpointARN: endpointARN, traktSlug: traktSlug)
        let server = serverPushInformation
        let unavailableServerValue = serverError ?? "not fetched"

        pushDataDebugItems = [
            PushDataDebugItem(property: "Endpoint ARN", localValue: local.enpointARN, serverValue: server?.enpointARN ?? unavailableServerValue),
            PushDataDebugItem(property: "Trakt ID", localValue: local.traktId, serverValue: server?.traktId ?? unavailableServerValue),
            PushDataDebugItem(property: "commentNewLikes", localValue: String(local.commentNewLikes), serverValue: server.map { String($0.commentNewLikes) } ?? unavailableServerValue),
            PushDataDebugItem(property: "commentNewReply", localValue: String(local.commentNewReply), serverValue: server.map { String($0.commentNewReply) } ?? unavailableServerValue),
            PushDataDebugItem(property: "commentNewMention", localValue: String(local.commentNewMention), serverValue: server.map { String($0.commentNewMention) } ?? unavailableServerValue),
            PushDataDebugItem(property: "activityNewFollower", localValue: String(local.activityNewFollower), serverValue: server.map { String($0.activityNewFollower) } ?? unavailableServerValue),
            PushDataDebugItem(property: "activityNewFollowRequest", localValue: String(local.activityNewFollowRequest), serverValue: server.map { String($0.activityNewFollowRequest) } ?? unavailableServerValue),
            PushDataDebugItem(property: "activityNewCollaboration", localValue: String(local.activityNewCollaboration), serverValue: server.map { String($0.activityNewCollaboration) } ?? unavailableServerValue),
            PushDataDebugItem(property: "backgroundRefresh", localValue: String(local.backgroundRefresh), serverValue: server.map { String($0.backgroundRefresh) } ?? unavailableServerValue),
            PushDataDebugItem(property: "liveActivityStartEndpointARN", localValue: local.liveActivityStartEndpointARN ?? "none", serverValue: server.map { $0.liveActivityStartEndpointARN ?? "none" } ?? unavailableServerValue)
        ]
    }

    private func currentPushInformation(endpointARN: String, traktSlug: String) -> PushInformationModel {
        return PushInformationModel(traktId: traktSlug,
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
    }

    private func topicDisplayName(_ topic: RemoteNotificationTopic) -> String {
        switch topic {
        case .trendingShows:
            return String(localized: "Trending shows")
        case .trendingMovies:
            return String(localized: "Trending movies")
        case .manualBlogPost:
            return String(localized: "Blog posts")
        case .manualUpdate:
            return String(localized: "App updates")
        case .test:
            return String(localized: "Test")
        }
    }

    private func endpointCustomUserData() -> String {
        return "\(UserManager.shared.currentUser?.slug ?? ""), \(endpointEnvironment()), \(Bundle.main.releaseVersionNumber!), \(Bundle.main.buildVersionNumber!)"
    }

    private func endpointEnvironment() -> String {
        return Bundle.main.isSimulator() ? "Simulator" : "App Store"
    }
}

private struct TroubleshootStatusRow: View {
    let title: String
    let status: TroubleshootStatus
    let waitingSystemImageName: String?
    let actionAccessibilityLabel: String?
    let action: (() -> Void)?

    init(title: String,
         status: TroubleshootStatus,
         waitingSystemImageName: String? = nil,
         actionAccessibilityLabel: String? = nil,
         action: (() -> Void)? = nil) {
        self.title = title
        self.status = status
        self.waitingSystemImageName = waitingSystemImageName
        self.actionAccessibilityLabel = actionAccessibilityLabel
        self.action = action
    }

    var body: some View {
        HStack(spacing: 10) {
            Text(title)
                .foregroundStyle(.primary)

            Spacer(minLength: 8)

            if status.isRunning {
                ProgressView()
                    .controlSize(.regular)
            }

            if let action = action, status.isRunning == false {
                Button(action: action) {
                    statusImage
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(actionAccessibilityLabel ?? title)
            } else {
                statusImage
            }
        }
    }

    private var statusImage: some View {
        Image(systemName: status.systemImageName(waitingSystemImageName: waitingSystemImageName))
            .font(.title3)
            .foregroundStyle(status.tint)
            .imageScale(.medium)
    }
}

private struct TroubleshootNavigationRow: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack {
                Text(title)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
        }
        .foregroundStyle(.primary)
    }
}

private struct RemoteNotificationsDebugItem: Hashable, Identifiable {
    let subtitle: String
    let body: String
    let copyValue: String?

    var id: String {
        return subtitle
    }

    init(subtitle: String, body: String, copyValue: String? = nil) {
        self.subtitle = subtitle
        self.body = body
        self.copyValue = copyValue
    }
}

private struct RemoteNotificationsDebugItemCell: View {
    let item: RemoteNotificationsDebugItem

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(item.subtitle)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(nil)

                Text(item.body)
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                    .lineLimit(nil)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if let copyValue = item.copyValue {
                Button {
                    UIPasteboard.general.string = copyValue
                } label: {
                    Image(systemName: "doc.on.doc")
                        .imageScale(.medium)
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .accessibilityLabel("Copy \(item.subtitle)")
            }
        }
    }
}

private struct PushDataDebugItem: Hashable, Identifiable {
    let property: String
    let localValue: String
    let serverValue: String

    var id: String {
        return property
    }

    var valuesMatch: Bool {
        return localValue == serverValue
    }
}

private struct PushDataDebugItemCell: View {
    let item: PushDataDebugItem

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(item.property)
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Image(systemName: item.valuesMatch ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(item.valuesMatch ? .green : .orange)
                    .accessibilityLabel(item.valuesMatch ? String(localized: "Values match") : String(localized: "Values differ"))
            }

            PushDataValueRow(title: String(localized: "Device"), value: item.localValue)
            PushDataValueRow(title: String(localized: "Server"), value: item.serverValue)
        }
    }
}

/// A short value sits on the title's line. One too long for that, like an ARN, goes under the title and wraps
/// from the leading edge.
private struct PushDataValueRow: View {
    let title: String
    let value: String

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack {
                Text(title)
                Spacer(minLength: 12)
                valueText
                    .lineLimit(1)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                valueText
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.footnote)
    }

    private var valueText: some View {
        Text(value)
            .foregroundStyle(.secondary)
            .textSelection(.enabled)
    }
}

private enum TroubleshootStatus: Equatable {
    case waiting
    case running
    case success
    case warning
    case failure
    case blocked
    case retry

    func systemImageName(waitingSystemImageName: String? = nil) -> String {
        switch self {
        case .waiting:
            return waitingSystemImageName ?? "circle"
        case .running:
            return "circle"
        case .success:
            return "checkmark.circle.fill"
        case .warning:
            return "exclamationmark.octagon.fill"
        case .failure:
            return "exclamationmark.octagon.fill"
        case .blocked:
            return "exclamationmark.octagon.fill"
        case .retry:
            return "arrow.clockwise.circle.fill"
        }
    }

    var tint: Color {
        switch self {
        case .waiting, .running, .blocked:
            return .gray
        case .success:
            return .green
        case .warning, .retry:
            return .orange
        case .failure:
            return .red
        }
    }

    var isRunning: Bool {
        return self == .running
    }
}

private enum RemoteNotificationsPushStatus {
    case waiting
    case running
    case success(String)
    case failure(String)

    var troubleshootStatus: TroubleshootStatus {
        switch self {
        case .waiting:
            return .waiting
        case .running:
            return .running
        case .success:
            return .success
        case .failure:
            return .retry
        }
    }
}

#if DEBUG
#Preview("Notifications Troubleshooting") {
    NavigationStack {
        NotificationsTroubleshootView()
    }
}
#endif

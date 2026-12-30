//
//  AppManager.swift
//  Rippple
//
//  Created by Kevin Cador on 19/02/2018.
//  Copyright © Trakt. All rights reserved.
//

import ActivityKit
import AuthenticationServices
import BackgroundTasks
import Foundation
import SafariServices
import StoreKit
import Toast
import UIKit
import WidgetKit

final class AppManager: NSObject, ASWebAuthenticationPresentationContextProviding {
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        return mainWindow!
    }

    static let shared = AppManager()
    func setup() {
        // Means setup has already been done!
        if isSetUp { return }

        // This should only happen if something starts the AppManager too soon
        guard mainWindow != nil else { return }
        isSetUp = true

        currentUserInterfaceStyle = UIUserInterfaceStyle(rawValue: UserDefaults.standard.integer(forKey: "AppManager.currentUserInterfaceStyle"))
        if let currentUserInterfaceStyle = currentUserInterfaceStyle {
            for windowScene in UIApplication.shared.connectedScenes {
                if let sceneDelegate = windowScene.delegate as? SceneDelegate,
                   let window = sceneDelegate.window {
                    DispatchQueue.main.async {
                        #if targetEnvironment(macCatalyst)
                        window.overrideUserInterfaceStyle = .unspecified
                        #else
                        window.overrideUserInterfaceStyle = currentUserInterfaceStyle
                        #endif
                    }
                }
            }
        }

        currentTint = RipppleTintColor(rawValue: UserDefaults(suiteName: RipppleAppearanceDefaults.suiteName)!.integer(forKey: RipppleAppearanceDefaults.tintKey))
        isTintedAppearanceEnabled = UserDefaults.standard.bool(forKey: RipppleAppearanceDefaults.tintedAppearanceKey)
        for windowScene in UIApplication.shared.connectedScenes {
            guard let windowScene = windowScene as? UIWindowScene,
                  let sceneDelegate = windowScene.delegate as? SceneDelegate,
                  let window = sceneDelegate.window else { continue }
            windowScene.traitOverrides.ripppleTintColor = currentTint ?? .original
            windowScene.traitOverrides.ripppleTintedAppearance = isTintedAppearanceEnabled
            applyAppearance(to: window)
        }

        confettiWindow?.windowLevel = .statusBar + 1000
        confettiWindow?.backgroundColor = .clear
//        confettiWindow?.isHidden = false
//        confettiWindow?.isUserInteractionEnabled = false

        _ = NotificationCenter.default.addObserver(forName: UIWindow.didBecomeVisibleNotification,
                                                   object: nil,
                                                   queue: nil) { [weak self] notification in
            guard let self = self else { return }
            guard let window = notification.object as? UIWindow,
                  let sceneDelegate = window.windowScene?.delegate as? SceneDelegate,
                  window === sceneDelegate.window else { return }
            self.applyAppearance(to: window)
        }
    }

    fileprivate func applyAppearance(to window: UIWindow) {
        #if targetEnvironment(macCatalyst)
        window.overrideUserInterfaceStyle = .unspecified
        #else
        window.overrideUserInterfaceStyle = currentUserInterfaceStyle ?? .unspecified
        #endif
        window.traitOverrides.ripppleTintColor = currentTint ?? .original
        window.traitOverrides.ripppleTintedAppearance = isTintedAppearanceEnabled
        window.backgroundColor = .ripppleViewBackground
        window.tintColor = (currentTint ?? .original).color
        #if targetEnvironment(macCatalyst)
        if let rootViewController = window.rootViewController {
            applyAppearance(to: rootViewController)
        }
        #endif
    }

    #if targetEnvironment(macCatalyst)
    fileprivate func applyAppearance(to viewController: UIViewController) {
        viewController.traitOverrides.ripppleTintColor = currentTint ?? .original
        viewController.traitOverrides.ripppleTintedAppearance = isTintedAppearanceEnabled
        viewController.viewIfLoaded?.tintColor = (currentTint ?? .original).color
        viewController.children.forEach { applyAppearance(to: $0) }
        if let presentedViewController = viewController.presentedViewController {
            applyAppearance(to: presentedViewController)
        }
    }
    #endif

    private var isSetUp = false

    fileprivate var windows: [UIWindow] {
        return UIApplication.shared.connectedScenes.compactMap { ($0.delegate as? SceneDelegate)?.window }
    }

    fileprivate var mainWindow: UIWindow? {
        return windows.first { $0.isKeyWindow && $0.windowScene?.activationState == .foregroundActive }
            ?? windows.first { $0.windowScene?.activationState == .foregroundActive }
            ?? windows.first
    }

    /// One window per visible scene: the one showing its topmost modal, so the toast is never covered.
    fileprivate var toastWindows: [UIWindow] {
        return windows.compactMap { window in
            guard let activationState = window.windowScene?.activationState,
                  activationState == .foregroundActive || activationState == .foregroundInactive else { return nil }
            var topViewController = window.rootViewController
            while let presentedViewController = topViewController?.presentedViewController, !presentedViewController.isBeingDismissed {
                topViewController = presentedViewController
            }
            return topViewController?.viewIfLoaded?.window ?? window
        }
    }

    fileprivate var confettiWindow: UIWindow? {
        return UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }?
            .windows
            .first ?? mainWindow
    }

    fileprivate var currentUserInterfaceStyle: UIUserInterfaceStyle? {
        didSet {
            if let currentUserInterfaceStyle = currentUserInterfaceStyle {
                UserDefaults.standard.set(currentUserInterfaceStyle.rawValue, forKey: "AppManager.currentUserInterfaceStyle")
                UserDefaults.standard.synchronize()
            }
        }
    }

    fileprivate var currentTint: RipppleTintColor? {
        didSet {
            if let currentTint = currentTint {
                UserDefaults(suiteName: RipppleAppearanceDefaults.suiteName)!.set(currentTint.rawValue,
                                                                                  forKey: RipppleAppearanceDefaults.tintKey)
                UserDefaults.standard.synchronize()
            }
        }
    }

    fileprivate var isTintedAppearanceEnabled = false {
        didSet {
            UserDefaults.standard.set(isTintedAppearanceEnabled, forKey: RipppleAppearanceDefaults.tintedAppearanceKey)
            UserDefaults.standard.synchronize()
        }
    }

    var isUserInteractionEnabled: Bool = true {
        didSet {
            setup()
            mainWindow?.isUserInteractionEnabled = isUserInteractionEnabled
        }
    }

    var scale: CGFloat {
        return mainWindow?.screen.scale ?? 2.0
    }

    var isUserInteractionEnabledWithLayer: Bool = true {
        didSet {
            isUserInteractionEnabled = isUserInteractionEnabledWithLayer

            if !isUserInteractionEnabledWithLayer {
                for window in toastWindows {
                    let containerView = SwiftMessages.containerView(in: window)
                    containerView.backgroundColor = .black.withAlphaComponent(0.7)
                    dimmedContainerViews.add(containerView)
                }
            } else {
                for containerView in dimmedContainerViews.allObjects {
                    containerView.backgroundColor = .clear
                }
                dimmedContainerViews.removeAllObjects()
            }
        }
    }

    private let dimmedContainerViews = NSHashTable<UIView>.weakObjects()

    override private init() {
        super.init()
    }

    func present(viewController: UIViewController, animated: Bool) {
        DispatchQueue.main.async {
            self.setup()
            guard let rootViewController = AppManager.shared.mainWindow?.rootViewController else { return }
            var presentingViewController = rootViewController
            while presentingViewController.presentedViewController != nil {
                presentingViewController = presentingViewController.presentedViewController!
            }
            presentingViewController.present(viewController, animated: animated)
        }
    }

    func scheduleNewBackgroundRefresh() {
        do {
            // default earliestBeginDate = 1h
            var earliestBeginDate = Date(timeIntervalSinceNow: 60 * 60)

            if #available(macCatalyst 27.3, *) {
                for activity in Activity<RipppleLiveActivityAttributes>.activities {
                    if let endDate = activity.content.state.entry.endDate, endDate >= .now {
                        // take the first enddate (should be less than the default anyway
                        if endDate < earliestBeginDate {
                            earliestBeginDate = endDate
                        }
                    }
                }
            }

            BGTaskScheduler.shared.cancelAllTaskRequests()

            let request = BGAppRefreshTaskRequest(identifier: "tv.trakt.towatch.refresh")
            request.earliestBeginDate = earliestBeginDate
            try BGTaskScheduler.shared.submit(request)
        } catch {
            print("Could not schedule app refresh: \(error)")
        }
    }

    func emitConfetti() {
        DispatchQueue.main.async {
            let confettiView = ConfettiView()
            self.confettiWindow?.addSubview(confettiView)
            confettiView.emit(with: [
                .shape(.square, #colorLiteral(red: 1, green: 0.5333333333, blue: 0.2235294118, alpha: 1)),
                .shape(.triangle, #colorLiteral(red: 0.2274509804, green: 0.7254901961, blue: 1, alpha: 1)),
                .shape(.circle, #colorLiteral(red: 0.1490196078, green: 0.8588235294, blue: 0.5568627451, alpha: 1)),
                .shape(.square, #colorLiteral(red: 0.9490196078, green: 0.2588235294, blue: 0.2588235294, alpha: 1)),
                .shape(.triangle, #colorLiteral(red: 1, green: 0.8235294118, blue: 0.2235294118, alpha: 1))
            ])
            Timer.scheduledTimer(withTimeInterval: 2.0,
                                 repeats: false) { _ in
                UIView.animate(withDuration: 0.5,
                               animations: {
                                   confettiView.alpha = 0
                               },
                               completion: { _ in
                                   confettiView.removeFromSuperview()
                               })
            }
        }
    }

    func emitEmoji(emoji: String) {
        emitEmojis([emoji, emoji])
    }

    func emitEmojis(_ emojis: [String]) {
        DispatchQueue.main.async {
            let confettiView = ConfettiView()
            self.confettiWindow?.addSubview(confettiView)
            confettiView.emit(with: emojis.map { .text($0) })
            Timer.scheduledTimer(withTimeInterval: 2.0,
                                 repeats: false) { _ in
                UIView.animate(withDuration: 0.5,
                               animations: {
                                   confettiView.alpha = 0
                               },
                               completion: { _ in
                                   confettiView.removeFromSuperview()
                               })
            }
        }
    }

    var mainAppIsDisplayed: Bool {
        setup()
        let rootViewController = mainWindow?.rootViewController
        return rootViewController is UISplitViewController || rootViewController is MainTabBarController
    }

    func checkRating() {
        let day: TimeInterval = 24 * 60 * 60
        let week: TimeInterval = 7 * day
        let fourMonths: TimeInterval = 120 * day
        let requiredActions = 5

        let defaults = UserDefaults.standard
        let referenceDateKey = "SKStoreReviewController.checkRating.dateFirstChecked"
        let intervalKey = "SKStoreReviewController.checkRating.nextCheckTimeInterval"
        let actionsKey = "SKStoreReviewController.checkRating.successfulActions"

        let actions = defaults.integer(forKey: actionsKey) + 1
        defaults.set(actions, forKey: actionsKey)
        guard let referenceDate = defaults.object(forKey: referenceDateKey) as? Date else {
            defaults.set(Date.now, forKey: referenceDateKey)
            defaults.set(week, forKey: intervalKey)
            return
        }

        // installs that were never asked still store the old two-month wait; installs already asked store six months or more
        let storedInterval = TimeInterval(defaults.integer(forKey: intervalKey))
        let interval = storedInterval >= fourMonths ? fourMonths : week
        guard actions >= requiredActions, Date.now >= referenceDate.addingTimeInterval(interval) else { return }
        guard let windowScene = mainWindow?.windowScene else { return }

        AppStore.requestReview(in: windowScene)
        defaults.set(Date.now, forKey: referenceDateKey)
        defaults.set(fourMonths, forKey: intervalKey)
        defaults.set(0, forKey: actionsKey)
    }

    func presentOfferCodeRedeemSheet() async {
        guard let windowScene = mainWindow?.windowScene else { return }
        try? await AppStore.presentOfferCodeRedeemSheet(in: windowScene)
    }
}

public extension UIApplication {
    internal var currentUserInterfaceStyle: UIUserInterfaceStyle {
        AppManager.shared.setup()
        return AppManager.shared.mainWindow?.overrideUserInterfaceStyle ?? .unspecified
    }

    internal var currentTint: RipppleTintColor {
        return AppManager.shared.currentTint ?? .original
    }

    internal var isTintedAppearanceEnabled: Bool {
        AppManager.shared.setup()
        return AppManager.shared.isTintedAppearanceEnabled
    }

    func setTintColor(tint: RipppleTintColor) {
        AppManager.shared.currentTint = tint
        for windowScene in UIApplication.shared.connectedScenes {
            guard let windowScene = windowScene as? UIWindowScene,
                  let sceneDelegate = windowScene.delegate as? SceneDelegate,
                  let window = sceneDelegate.window else { continue }
            windowScene.traitOverrides.ripppleTintColor = tint
            AppManager.shared.applyAppearance(to: window)
        }
        reloadTintedWidgetTimelines()
    }

    func setTintedAppearance(enabled: Bool) {
        AppManager.shared.isTintedAppearanceEnabled = enabled
        for windowScene in UIApplication.shared.connectedScenes {
            guard let windowScene = windowScene as? UIWindowScene,
                  let sceneDelegate = windowScene.delegate as? SceneDelegate,
                  let window = sceneDelegate.window else { continue }
            windowScene.traitOverrides.ripppleTintedAppearance = enabled
            AppManager.shared.applyAppearance(to: window)
        }
        reloadTintedWidgetTimelines()
    }

    private func reloadTintedWidgetTimelines() {
        WidgetCenter.shared.reloadTimelines(ofKind: ToWatchWidgetStorage.kind)
        WidgetCenter.shared.reloadTimelines(ofKind: ActivityPunchcardWidgetStorage.kind)
        WidgetCenter.shared.reloadTimelines(ofKind: WatchingControlWidgetStorage.kind)
    }

    func setDarkMode() {
        for windowScene in UIApplication.shared.connectedScenes {
            if let sceneDelegate = windowScene.delegate as? SceneDelegate,
               let window = sceneDelegate.window {
                window.overrideUserInterfaceStyle = .dark
            }
        }
        AppManager.shared.currentUserInterfaceStyle = .dark
    }

    func setLightMode() {
        for windowScene in UIApplication.shared.connectedScenes {
            if let sceneDelegate = windowScene.delegate as? SceneDelegate,
               let window = sceneDelegate.window {
                window.overrideUserInterfaceStyle = .light
            }
        }
        AppManager.shared.currentUserInterfaceStyle = .light
    }

    func setSystemMode() {
        for windowScene in UIApplication.shared.connectedScenes {
            if let sceneDelegate = windowScene.delegate as? SceneDelegate,
               let window = sceneDelegate.window {
                window.overrideUserInterfaceStyle = .unspecified
            }
        }
        AppManager.shared.currentUserInterfaceStyle = .unspecified
    }

    func switchToMainApp() {
        AppManager.shared.setup()
        for window in AppManager.shared.windows where !(window.rootViewController is UISplitViewController) && !(window.rootViewController is MainTabBarController) {
            let rootViewController = (window.rootViewController as? UINavigationController)?.viewControllers.first
            let viewController: UIViewController
            switch SceneDelegate.WindowMode(configurationName: window.windowScene?.session.configuration.name) {
            case .main:
                showMainApp(in: window)
                continue
            case .profile:
                guard !(rootViewController is ProfileViewController) else { continue }
                viewController = UIStoryboard(name: "Profile", bundle: nil).instantiateViewController(identifier: "ProfileViewController")
            case .media:
                guard !(rootViewController is MediaViewController) else { continue }
                if let media = (window.windowScene?.delegate as? SceneDelegate)?.standaloneMedia {
                    let mediaViewController = UIStoryboard(name: "Main", bundle: nil).instantiateViewController(identifier: "MediaViewController") as! MediaViewController
                    mediaViewController.media = media
                    mediaViewController.isStandaloneWindow = true
                    viewController = mediaViewController
                } else {
                    viewController = UIViewController()
                    var configuration = UIContentUnavailableConfiguration.empty()
                    configuration.text = String(localized: "Unable to Restore Media")
                    configuration.secondaryText = String(localized: "Open the media in a new window again.")
                    viewController.contentUnavailableConfiguration = configuration
                }
            }
            window.setRootViewController(StyledNavigationController(rootViewController: viewController), options: TransitionOptions(direction: .fade, style: .easeInOut))
        }

        if DeeplinkManager.shared.shouldOpenDeeplink() {
            switchToDeeplink()
        }
    }

    private func showMainApp(in window: UIWindow) {
        let compactViewController = UIStoryboard(name: "Main", bundle: nil).instantiateInitialViewController()!

        let splitViewController = SplitViewController(style: .doubleColumn)
        splitViewController.primaryBackgroundStyle = .sidebar
        splitViewController.minimumPrimaryColumnWidth = 200
        splitViewController.maximumPrimaryColumnWidth = 500

        #if targetEnvironment(macCatalyst)
        let lastWidth = UserDefaults.standard.float(forKey: "SplitViewController.preferredPrimaryColumnWidth")
        let initialWidth = lastWidth > 0 ? CGFloat(lastWidth) : 300
        splitViewController.preferredPrimaryColumnWidth = initialWidth

        #endif

        let primary = SidebarViewController()
        splitViewController.setViewController(primary, for: .primary)
        let browseViewController = UIStoryboard(name: "Browse", bundle: nil).instantiateInitialViewController()!
        splitViewController.setViewController(browseViewController, for: .secondary)
        splitViewController.setViewController(compactViewController, for: .compact)

        if UIDevice.current.userInterfaceIdiom == .phone {
            let transitionOptions = TransitionOptions(direction: .fade, style: .easeInOut)
            window.setRootViewController(compactViewController, options: transitionOptions)
        } else {
            let transitionOptions = TransitionOptions(direction: .fade, style: .easeInOut)
            window.setRootViewController(splitViewController, options: transitionOptions)
        }
    }

    func switchToLogin() {
        SessionManager.shared.logout()
        UserManager.shared.logout()

        showLoginInAllWindows()
    }

    @discardableResult
    private func showLoginInAllWindows() -> UIViewController? {
        AppManager.shared.setup()
        let mainWindow = AppManager.shared.mainWindow
        for window in AppManager.shared.windows {
            let login = UIStoryboard(name: "Login", bundle: nil).instantiateInitialViewController()!
            let transitionOptions = TransitionOptions(direction: .fade, style: .easeInOut)
            window.setRootViewController(login, options: transitionOptions)
        }
        return mainWindow?.rootViewController
    }

    func switchToLogin401() {
        SessionManager.shared.logout()
        UserManager.shared.logout()

        guard let login = showLoginInAllWindows() else { return }

        let alertController = UIAlertController(title: String(localized: "Logged Out"),
                                                message: String(localized: "You have been automatically logged out of Trakt. You must sign in to Trakt again.\nRebooting your device may help if the problem persists."),
                                                preferredStyle: .alert)
        alertController.addAction(UIAlertAction(title: String(localized: "Okay"), style: .default, handler: { _ in
            onNeedsToShowLoginTransmitter.broadcast(true)
        }))

        login.present(alertController, animated: true)
    }

    func switchToLogin423() {
        SessionManager.shared.logout()
        UserManager.shared.logout()

        guard let login = showLoginInAllWindows() else { return }

        let alertController = UIAlertController(title: String(localized: "Locked User Account"),
                                                message: String(localized: "Please contact Trakt support (support.trakt.tv) so they can unlock your account."),
                                                preferredStyle: .alert)
        alertController.addAction(UIAlertAction(title: String(localized: "Okay"), style: .cancel))
        alertController.addAction(UIAlertAction(title: String(localized: "Trakt Support"), style: .default, handler: { _ in
            UIApplication.shared.present(SFSafariViewController(url: URL(string: "https://support.trakt.tv")!))
        }))

        login.present(alertController, animated: true)
    }

    func vipOnly() {
        let alertController = UIAlertController(title: String(localized: "Trakt VIP Only"),
                                                message: String(localized: "This feature is only available to Trakt VIP users."),
                                                preferredStyle: .alert)
        alertController.addAction(UIAlertAction(title: String(localized: "Okay"), style: .cancel))

        alertController.addAction(UIAlertAction(title: String(localized: "Get Trakt VIP"), style: .default, handler: { _ in
            if let url = URL(string: "https://app.trakt.tv/vip"),
               UIApplication.shared.canOpenURL(url) {
                UIApplication.shared.open(url)
            }
        }))

        AppManager.shared.setup()
        present(alertController)
    }

    /// Offers Trakt VIP to free accounts. VIP accounts see their limits instead.
    internal func presentAccountLimitReached(for benefit: VIPBenefit) {
        if UserManager.shared.isCurrentVIP {
            presentTraktLimits(limitReached: true)
        } else {
            switchToPurchase(for: benefit)
        }
    }

    internal func presentTraktLimits(limitReached: Bool = false) {
        AppManager.shared.setup()
        var presented = AppManager.shared.mainWindow?.rootViewController
        while let controller = presented {
            if controller is RipppleHostingController<TraktLimitsView> { return }
            presented = controller.presentedViewController
        }
        let controller = RipppleHostingController(rootView: TraktLimitsView(limitReached: limitReached, close: {}))
        controller.setRootView(TraktLimitsView(limitReached: limitReached, close: { [weak controller] in
            guard let controller = controller else { return }
            guard !controller.isBeingDismissed else { return }
            controller.dismiss(animated: true)
        }))
        controller.modalPresentationStyle = .formSheet
        controller.preferredContentSize = CGSize(width: 540, height: 700)
        #if !targetEnvironment(macCatalyst)
        if let sheet = controller.sheetPresentationController {
            sheet.detents = [.large()]
            sheet.prefersGrabberVisible = true
        }
        #endif
        present(controller)
    }

    func comeBackToMainApp() {
        AppManager.shared.setup()
        AppManager.shared.mainWindow?.rootViewController?.dismiss(animated: true, completion: nil)
    }

    func isModalDisplayed() -> Bool {
        guard let mainWindow = AppManager.shared.mainWindow else { return false }
        var presentingViewController = mainWindow.rootViewController
        while let presentedViewController = presentingViewController?.presentedViewController {
            presentingViewController = presentedViewController
        }
        return presentingViewController != mainWindow.rootViewController
    }

    func present(_ viewControllerToPresent: UIViewController) {
        guard var presentingViewController = AppManager.shared.mainWindow?.rootViewController else { return }
        while let presentedViewController = presentingViewController.presentedViewController {
            presentingViewController = presentedViewController
        }
        viewControllerToPresent.popoverPresentationController?.sourceView = presentingViewController.view
        viewControllerToPresent.popoverPresentationController?.permittedArrowDirections = []
        #if targetEnvironment(macCatalyst)
        viewControllerToPresent.popoverPresentationController?.sourceRect = CGRect(x: presentingViewController.view.bounds.midX - 100, y: presentingViewController.view.bounds.midY - 100, width: 1, height: 1)
        #endif
        presentingViewController.present(viewControllerToPresent, animated: true)
    }

    internal func openStats(mode: TraktStatsViewController.StatsMode) {
        if UserManager.shared.canAccessStats(for: mode.user) {
            let embed = TraktStatsViewController()
            embed.mode = mode
            let navigationController = StyledNavigationController(rootViewController: embed)
            navigationController.view.tintColor = UIColor.systemPurple
            present(navigationController)
        } else {
            vipOnly()
        }
    }

    func checkVersionNow(version: Int) {
        guard let buildNumber = Int(Bundle.main.buildVersionNumber ?? "") else { return }
        if version > buildNumber {
            if let url = URL(string: "https://apps.apple.com/app/id6758765611"),
               UIApplication.shared.canOpenURL(url) {
                UIApplication.shared.open(url)
            }
        } else {
            // do nothing
        }
    }

    func switchToDeeplink() {
        if let mainWindow = AppManager.shared.mainWindow,
           DeeplinkManager.shared.handleDeeplinkWithResponders(in: mainWindow) {
            return
        }
        let main = UIStoryboard(name: "Main", bundle: nil).instantiateViewController(withIdentifier: "deeplink")
        present(main)
    }

    internal func switchToPurchase(for benefit: VIPBenefit) {
        if UserManager.shared.currentUser == nil {
            onNeedsToShowLoginTransmitter.broadcast(true)
            return
        }
        let main = UIStoryboard(name: "Main", bundle: nil).instantiateViewController(withIdentifier: "subscribe modal")
        if let modal = (main as? UINavigationController)?.viewControllers.first as? PurchaseModalViewController {
            modal.benefit = benefit
        }
        present(main)
    }

    func switchToCurrentlyWatching(zoomSourceView: UIView?) {
        guard let watchingItem = WatchingManager.shared.watchingItem else { return }

        guard let navigationController = UIStoryboard(name: "Main", bundle: nil).instantiateViewController(withIdentifier: "watching") as? UINavigationController else { return }
        guard let mediaViewController = navigationController.viewControllers.first as? MediaViewController else { return }

        navigationController.modalPresentationStyle = .formSheet

        mediaViewController.isDeeplink = true
        mediaViewController.media = MediaModel(item: watchingItem)

        if let zoomSourceView = zoomSourceView {
            navigationController.preferredTransition = .zoom(sourceViewProvider: { _ in
                zoomSourceView
            })
        }

        present(navigationController)
    }
}

enum SwiftMessages {
    private static var toasts = [(Toast, Style)]()

    enum Style {
        case content
        case error(Error)
        case standout
        case loading
        case retry(Int)
        /// Stays up until `hideOutage()`.
        case outage
    }

    static func hideLoading() {
        toasts.removeAll { toast, style in
            guard case .loading = style else { return false }
            toast.close()
            return true
        }
    }

    static func hideOutage() {
        toasts.removeAll { toast, style in
            guard case .outage = style else { return false }
            toast.close()
            return true
        }
    }

    static func show(message: String, style: Style? = .content) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async {
                show(message: message, style: style)
            }
            return
        }

        if UserManager.shared.currentUser == nil {
            return
        }

        guard let style = style else { return }

        let hostViews = AppManager.shared.toastWindows.map { hostView(in: $0) }
        if hostViews.isEmpty {
            return // no window is a bad sign, abort
        }

        if case .outage = style {
            let isShowing = toasts.contains { toast, style in
                guard case .outage = style else { return false }
                return toast.view.superview != nil
            }
            if isShowing { return }
        }

        for toast in toasts {
            // if there's already a retry toast and this is currently a retry toast we are asking to display, we return
            if case .retry = toast.1, toast.0.view.superview != nil { return }
            toast.0.close()
        }
        toasts.removeAll()

        var tintColor: UIColor?
        var subtext: String?
        var retryDate: Date?
        let duration: TimeInterval
        let haptic: UINotificationFeedbackGenerator.FeedbackType
        switch style {
        case .content:
            duration = 3
            haptic = .success
        case .error(let error):
            tintColor = .systemRed
            subtext = error.localizedDescription
            duration = 5
            haptic = .error
        case .standout:
            tintColor = (AppManager.shared.currentTint ?? .original).color
            duration = 5
            haptic = .error
        case .loading:
            duration = 3000 // should be dismissed by the confirmation or error banner
            haptic = .warning
        case .retry(let retryAfter):
            subtext = String(localized: "Waiting for auto-retry...")
            retryDate = Date.now.addingTimeInterval(TimeInterval(retryAfter))
            duration = TimeInterval(retryAfter)
            haptic = .warning
        case .outage:
            tintColor = .systemOrange
            duration = 3000
            haptic = .warning
        }

        UINotificationFeedbackGenerator().notificationOccurred(haptic)

        for hostView in hostViews {
            let view = Bundle.main.loadNibNamed("RipppleMessage", owner: nil, options: nil)?.first as! RipppleBannerMessage

            view.applyGlass(tintColor: tintColor)
            view.message.text = message
            view.subtext.text = subtext
            view.subtext.isHidden = subtext == nil
            if let retryDate = retryDate {
                view.date = retryDate
            }

            let appleToastView = AppleToastView(child: view, config: .init(darkBackgroundColor: .clear, lightBackgroundColor: .clear))
            let config = ToastConfiguration(
                dismissBy: [.time(time: duration)],
                animationTime: 0.2,
                attachTo: hostView
            )
            let toast = Toast.custom(view: appleToastView, config: config)

            toast.show()

            toasts.append((toast, style))
        }
    }

    fileprivate static func containerView(in window: UIWindow) -> UIView {
        if let containerView = window.viewWithTag(6481548447) {
            return containerView
        }
        let containerView = PassThroughView(frame: window.bounds)
        containerView.tag = 6481548447
        containerView.backgroundColor = .clear
        containerView.isUserInteractionEnabled = true
        containerView.layer.zPosition = 1000
        containerView.translatesAutoresizingMaskIntoConstraints = false
        window.addSubview(containerView)
        NSLayoutConstraint.activate([
            containerView.topAnchor.constraint(equalTo: window.topAnchor),
            containerView.bottomAnchor.constraint(equalTo: window.bottomAnchor),
            containerView.leadingAnchor.constraint(equalTo: window.leadingAnchor),
            containerView.trailingAnchor.constraint(equalTo: window.trailingAnchor)
        ])
        return containerView
    }

    private static func hostView(in window: UIWindow) -> ToastHostView {
        let containerView = containerView(in: window)
        if let hostView = containerView.subviews.compactMap({ $0 as? ToastHostView }).first {
            return hostView
        }
        let hostView = ToastHostView()
        containerView.addSubview(hostView)
        hostView.pin(in: containerView, safeAreaOf: window)
        return hostView
    }
}

/// Holds the toasts of a window. Toast centres them on its superview, so this view spans the safe area horizontally,
/// moves to the right of the hinge while a Duo is half folded, and keeps the pill off the top edge or just under the
/// Mac title bar.
private final class ToastHostView: PassThroughView {
    private static let hingeClearance: CGFloat = 36
    /// Keeps the pill off the screen's top edge when nothing sits there, as on a Duo whose status bar is on the side.
    private static let minimumTopInset: CGFloat = 16

    private var leftConstraint: NSLayoutConstraint?

    private var isHalfFolded = false {
        didSet {
            guard isHalfFolded != oldValue else { return }
            setNeedsLayout()
        }
    }

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        backgroundColor = .clear
        insetsLayoutMarginsFromSafeArea = false
        updateTopMargin()

        #if !targetEnvironment(macCatalyst)
        if #available(iOS 27.1, *) {
            let hingeInteraction = UIHingeInteraction { [weak self] _, update in
                guard let self = self else { return }
                self.isHalfFolded = update.hinge?.status == .partiallyOpen
            }
            addInteraction(hingeInteraction)
        }
        #endif
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func pin(in containerView: UIView, safeAreaOf window: UIWindow) {
        let leftConstraint = leftAnchor.constraint(equalTo: window.safeAreaLayoutGuide.leftAnchor)
        NSLayoutConstraint.activate([
            topAnchor.constraint(equalTo: containerView.topAnchor),
            bottomAnchor.constraint(equalTo: containerView.bottomAnchor),
            rightAnchor.constraint(equalTo: window.safeAreaLayoutGuide.rightAnchor),
            leftConstraint
        ])
        self.leftConstraint = leftConstraint
    }

    override func layoutSubviews() {
        updateHingeConstraint()
        super.layoutSubviews()
    }

    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        updateTopMargin()
    }

    /// The fold runs down the middle of the screen while it is landscape, so a half-folded Duo shows the pill on the
    /// right half instead of across the hinge.
    private func updateHingeConstraint() {
        guard let leftConstraint = leftConstraint, let window = window else { return }
        var constant: CGFloat = 0
        if isHalfFolded, let screen = window.windowScene?.screen, screen.bounds.width > screen.bounds.height {
            let hingeX = window.convert(CGPoint(x: screen.bounds.midX, y: screen.bounds.midY), from: screen.coordinateSpace).x
            let safeLeft = window.safeAreaInsets.left
            if hingeX > safeLeft, hingeX < window.bounds.width - window.safeAreaInsets.right {
                constant = hingeX + ToastHostView.hingeClearance - safeLeft
            }
        }
        guard leftConstraint.constant != constant else { return }
        leftConstraint.constant = constant
    }

    private func updateTopMargin() {
        #if targetEnvironment(macCatalyst)
        // Toast pads the pill by 10 pt, so this leaves a 4 pt gap under the title bar.
        directionalLayoutMargins.top = safeAreaInsets.top - 6
        #else
        directionalLayoutMargins.top = max(safeAreaInsets.top, ToastHostView.minimumTopInset) + 8
        #endif
    }
}

class PassThroughView: UIView {
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        for subview in subviews {
            if !subview.isHidden && subview.isUserInteractionEnabled && subview.point(inside: convert(point, to: subview), with: event) {
                return true
            }
        }
        return false
    }
}

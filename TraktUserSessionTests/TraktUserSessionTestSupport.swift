//
//  TraktUserSessionTestSupport.swift
//  TraktUserSessionTests
//
//  Created by Kevin Cador on 24/11/2026.
//  Copyright © Trakt. All rights reserved.
//

import Foundation
@testable import Rippple
import Testing
import UIKit

/// Wraps every session test. A test replaces the profile and the activity dates the app caches, so the simulator's
/// own are put back when it ends: a simulator that is signed in stays as it was.
struct SessionTestScope: TestTrait, SuiteTrait, TestScoping {
    var isRecursive: Bool {
        return true
    }

    func provideScope(for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void) async throws {
        // The cleanup also follows a test that throws.
        let outcome: Result<Void, Error>
        do {
            try await function()
            outcome = .success(())
        } catch {
            outcome = .failure(error)
        }
        await SessionTestBench.leave()
        try outcome.get()
    }
}

/// Holds what a completion handler was given.
final class Box<Value> {
    var value: Value?
}

/// What every session test starts from and looks at. The tests run the app's own `SessionManager`, `UserManager` and
/// `TraktStatusCheckManager`, in an app launched without its other managers, against `TraktStub`.
@MainActor
enum SessionTestBench {
    /// Short enough for a test, long enough to tell one try from the next.
    static let unauthorizedRetryDelays: [TimeInterval] = [0.05, 0.05, 0.05]

    private static let cachedKeys = ["Rippple.currentUser", "TraktStatusCheckManager.lastActivities"]
    private static var simulatorCache = [String: Any]()
    private static var isPrepared = false
    private static var namesGiven = 0

    /// Every name is new, so a refresh token one test had refused is unknown to the next.
    static func name(_ token: String) -> String {
        namesGiven += 1
        return "\(token)\(namesGiven)"
    }

    /// Leaves the app signed out, with no profile, no alert and no request on its way.
    static func reset() async {
        // Outside its scheme the app holds the simulator's real session, which a reset would end.
        precondition(KeychainStore.usesTestStore, "Run the session tests from the TraktUserSessionTests scheme.")
        if !isPrepared {
            isPrepared = true
            TraktAPIProvider.stubProtocolClass = TraktStub.self
            UserManager.unauthorizedRetryDelays = unauthorizedRetryDelays
            for key in cachedKeys {
                simulatorCache[key] = UserDefaults.standard.object(forKey: key)
            }
        }
        await quiet()
        TraktStub.reset()
        TraktStatusCheckManager.shared.refreshTimer?.invalidate()
        TraktStatusCheckManager.shared.lastSessionCheck = nil
        SwiftMessages.hideOutage()
        SessionManager.shared.token = nil
        // A plain screen: the login page would open the whole app as soon as a test signs in.
        window?.rootViewController = UIViewController()
        await quiet()
        TraktStub.reset()
    }

    /// Ends a test: signed out, with the simulator's own cached profile and activity dates back in place.
    static func leave() async {
        await quiet()
        SessionManager.shared.token = nil
        for key in cachedKeys {
            UserDefaults.standard.set(simulatorCache[key], forKey: key)
        }
    }

    /// Signs in the way a kept login leaves the app. A due token is older than a day.
    @discardableResult
    static func signIn(_ accessToken: String, isDue: Bool = false, hasCachedProfile: Bool = true) -> Token {
        let createdAt = Date().timeIntervalSince1970 - (isDue ? 90000 : 0)
        let token = Token(accessToken: accessToken, tokenType: "bearer", expiresIn: 86400, refreshToken: "r-\(accessToken)", scope: "public", createdAt: createdAt)
        SessionManager.shared.token = token
        TraktAPIProvider.source.token = accessToken
        if hasCachedProfile {
            UserManager.shared.currentUser = profile(of: accessToken)
        }
        return token
    }

    /// The profile `TraktStub` gives the account behind an access token.
    static func profile(of accessToken: String) -> User? {
        let settings = try? TraktAPIProvider.decoder.decode(Settings.self, from: Data(TraktStub.settingsBody(for: accessToken).utf8))
        return settings?.user
    }

    // MARK: - Waiting

    /// Waits for something that should happen.
    static func eventually(within timeout: TimeInterval = 5, _ condition: @MainActor () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 20000000)
        }
        return condition()
    }

    /// Waits long enough for something that should not happen to have happened.
    static func settle(for seconds: TimeInterval = 0.4) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1000000000))
    }

    /// Returns once no request has been on its way for a moment, retries included.
    static func quiet() async {
        let stillness = (UserManager.unauthorizedRetryDelays.max() ?? 0) + 0.25
        var idleSince: Date?
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline {
            if TraktStub.isIdle {
                let since = idleSince ?? Date()
                idleSince = since
                if Date().timeIntervalSince(since) > stillness { return }
            } else {
                idleSince = nil
            }
            try? await Task.sleep(nanoseconds: 20000000)
        }
    }

    // MARK: - What the user would see

    static var window: UIWindow? {
        return UIApplication.shared.connectedScenes.compactMap { ($0.delegate as? SceneDelegate)?.window }.first
    }

    private static var alerts: [UIAlertController] {
        var alerts = [UIAlertController]()
        var topViewController = window?.rootViewController
        while let presentedViewController = topViewController?.presentedViewController {
            if let alert = presentedViewController as? UIAlertController, !alert.isBeingDismissed {
                alerts.append(alert)
            }
            topViewController = presentedViewController
        }
        return alerts
    }

    /// The title of the alert on screen.
    static var alertTitle: String? {
        return alerts.last?.title
    }

    static var alertCount: Int {
        return alerts.count
    }

    /// Does what tapping a button of the alert on screen does: the alert goes away, then the button's action runs.
    static func tapAlertButton(_ title: String) async {
        guard let alert = alerts.last, let action = alert.actions.first(where: { $0.title == title }) else {
            Issue.record("No alert with a \(title) button is on screen")
            return
        }
        // UIKit ignores a dismissal asked for while the alert is still appearing.
        _ = await eventually { !alert.isBeingPresented }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            alert.dismiss(animated: false) {
                continuation.resume()
            }
        }
        // UIKit keeps the action's closure to itself.
        typealias Handler = @convention(block) (UIAlertAction) -> Void
        guard let handler = action.value(forKey: "handler") else { return }
        unsafeBitCast(handler as AnyObject, to: Handler.self)(action)
    }

    /// The toasts with this message that are on screen.
    static func toasts(_ message: String) -> [UIView] {
        func toasts(in view: UIView) -> [UIView] {
            if let banner = view as? RipppleBannerMessage {
                return banner.message.text == message ? [banner] : []
            }
            return view.subviews.flatMap(toasts)
        }
        return window.map(toasts) ?? []
    }

    static func toastCount(_ message: String) -> Int {
        return toasts(message).count
    }
}

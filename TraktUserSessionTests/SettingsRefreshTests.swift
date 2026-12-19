//
//  SettingsRefreshTests.swift
//  TraktUserSessionTests
//
//  Created by Kevin Cador on 24/11/2026.
//  Copyright © Trakt. All rights reserved.
//

import Foundation
@testable import Rippple
import Testing

extension TraktUserSessionTests {
    /// The everyday settings fetch: at every wake-up with a usable token, from the About buttons, and from Retry Now.
    /// It keeps the user's info current and must stay out of the way when it fails.
    @Suite("Settings refresh")
    @MainActor
    struct SettingsRefresh {
        private let token: Token

        init() async {
            await SessionTestBench.reset()
            token = SessionTestBench.signIn(SessionTestBench.name("A"))
        }

        private var accessToken: String {
            return token.accessToken
        }

        // MARK: - Failing quietly

        @Test("A request iOS cancelled is silent with a cached profile")
        func cancelledIsSilent() async {
            TraktStub.on(.settings) { _, _ in .noAnswer(.cancelled) }

            SessionManager.shared.wakeUp { _ in }
            await SessionTestBench.quiet()

            #expect(TraktStub.log == ["settings \(accessToken)"])
            #expect(SessionTestBench.alertTitle == nil)
            #expect(SessionManager.shared.token?.accessToken == accessToken)
            #expect(UserManager.shared.currentUser == SessionTestBench.profile(of: accessToken))
        }

        @Test("No connection is silent with a cached profile, after two retries")
        func offlineIsSilent() async {
            TraktStub.on(.settings) { _, _ in .noAnswer(.notConnectedToInternet) }

            SessionManager.shared.wakeUp { _ in }
            #expect(await SessionTestBench.eventually { TraktStub.calls(to: .settings).count == 3 })
            await SessionTestBench.quiet()

            #expect(TraktStub.log == Array(repeating: "settings \(accessToken)", count: 3))
            #expect(SessionTestBench.alertTitle == nil)
            #expect(SessionManager.shared.token?.accessToken == accessToken)
        }

        @Test("A 503 is silent with a cached profile")
        func serverErrorIsSilent() async {
            TraktStub.on(.settings) { _, _ in .status(503) }

            SessionManager.shared.wakeUp { _ in }
            #expect(await SessionTestBench.eventually { TraktStub.calls(to: .settings).count == 3 })
            await SessionTestBench.quiet()

            #expect(SessionTestBench.alertTitle == nil)
            #expect(SessionManager.shared.token?.accessToken == accessToken)
            #expect(TraktStub.calls(to: .tokenRefresh).isEmpty)
        }

        // MARK: - No cached profile

        @Test("Without a cached profile a failure shows the restore alert, once for two fetches")
        func failureWithoutProfileAlertsOnce() async {
            UserManager.shared.currentUser = nil
            TraktStub.on(.settings) { _, _ in .noAnswer(.cancelled) }

            SessionManager.shared.wakeUp { _ in }
            SessionManager.shared.wakeUp { _ in }

            #expect(await SessionTestBench.eventually { SessionTestBench.alertTitle == "Unable to Restore Session" })
            await SessionTestBench.quiet()
            #expect(TraktStub.calls(to: .settings).count == 2)
            #expect(SessionTestBench.alertCount == 1)
        }

        @Test("Retry Now shows the alert again while it fails, then lets the settings in")
        func retryNow() async {
            UserManager.shared.currentUser = nil
            TraktStub.on(.settings) { _, _ in .noAnswer(.cancelled) }
            SessionManager.shared.wakeUp { _ in }
            #expect(await SessionTestBench.eventually { SessionTestBench.alertTitle == "Unable to Restore Session" })

            await SessionTestBench.tapAlertButton("Retry Now")
            #expect(await SessionTestBench.eventually { TraktStub.calls(to: .settings).count == 2 })
            #expect(await SessionTestBench.eventually { SessionTestBench.alertTitle == "Unable to Restore Session" })

            TraktStub.on(.settings) { call, _ in .status(200, body: TraktStub.settingsBody(for: call.bearer)) }
            await SessionTestBench.tapAlertButton("Retry Now")
            #expect(await SessionTestBench.eventually { UserManager.shared.currentUser == SessionTestBench.profile(of: accessToken) })
            #expect(SessionTestBench.alertTitle == nil)
        }

        @Test("Sign Out on the restore alert ends the session")
        func signOutFromAlert() async {
            UserManager.shared.currentUser = nil
            TraktStub.on(.settings) { _, _ in .noAnswer(.cancelled) }
            SessionManager.shared.wakeUp { _ in }
            #expect(await SessionTestBench.eventually { SessionTestBench.alertTitle == "Unable to Restore Session" })

            await SessionTestBench.tapAlertButton("Sign Out")

            #expect(await SessionTestBench.eventually { SessionManager.shared.isLoggedOut && TraktStub.calls(to: .revoke).count == 1 })
            #expect(KeychainStore.token() == nil)
        }

        // MARK: - Asked by the user

        @Test("A caller that asked gets the outcome: none on success, the error on failure")
        func completionReportsTheOutcome() async {
            let success = Box<Error?>()
            UserManager.shared.refreshSettings { success.value = .some($0) }
            #expect(await SessionTestBench.eventually { success.value != nil })
            #expect(success.value.flatMap { $0 } == nil)

            TraktStub.on(.settings) { _, _ in .noAnswer(.cancelled) }
            let failure = Box<Error?>()
            UserManager.shared.refreshSettings { failure.value = .some($0) }
            #expect(await SessionTestBench.eventually { failure.value != nil })
            #expect(failure.value.flatMap { $0 } != nil)
            #expect(SessionTestBench.alertTitle == nil)
        }

        // MARK: - A refused token

        @Test("A 401 that passes within four tries needs no token refresh")
        func passingRefusalIsRetried() async {
            TraktStub.on(.settings) { call, occurrence in
                occurrence <= 2 ? .status(401) : .status(200, body: TraktStub.settingsBody(for: call.bearer))
            }

            UserManager.shared.refreshSettings()
            #expect(await SessionTestBench.eventually { TraktStub.calls(to: .settings).count == 3 })
            await SessionTestBench.quiet()

            #expect(TraktStub.log == Array(repeating: "settings \(accessToken)", count: 3))
            #expect(SessionManager.shared.token?.accessToken == accessToken)
        }

        @Test("Four 401s refresh the token once, and the session carries on with the new one")
        func refusedTokenIsRefreshed() async {
            let newAccessToken = SessionTestBench.name("B")
            TraktStub.on(.settings) { [accessToken] call, _ in
                call.bearer == accessToken ? .status(401) : .status(200, body: TraktStub.settingsBody(for: call.bearer))
            }
            TraktStub.on(.tokenRefresh) { _, _ in .status(200, body: TraktStub.tokenBody(newAccessToken)) }

            UserManager.shared.refreshSettings()

            #expect(await SessionTestBench.eventually { UserManager.shared.currentUser == SessionTestBench.profile(of: newAccessToken) })
            await SessionTestBench.quiet()
            #expect(TraktStub.log == Array(repeating: "settings \(accessToken)", count: 4) + ["refresh \(token.refreshToken)", "settings \(newAccessToken)"])
            #expect(SessionManager.shared.token?.accessToken == newAccessToken)
            #expect(KeychainStore.token()?.accessToken == newAccessToken)
            #expect(TraktAPIProvider.source.token == newAccessToken)
            #expect(SessionTestBench.alertTitle == nil)
        }

        @Test("Four 401s and a refused refresh token end the session")
        func refusedTokenAndRefreshTokenLogOut() async {
            TraktStub.on(.settings) { _, _ in .status(401) }
            TraktStub.on(.tokenRefresh) { _, _ in .status(400, body: TraktStub.invalidGrantBody) }

            UserManager.shared.refreshSettings()

            #expect(await SessionTestBench.eventually { SessionTestBench.alertTitle == "Logged Out" })
            await SessionTestBench.quiet()
            #expect(TraktStub.log == Array(repeating: "settings \(accessToken)", count: 4) + ["refresh \(token.refreshToken)", "revoke \(accessToken)"])
            #expect(TraktStub.calls(to: .revoke).first?.body["client_id"] == TraktAPIConfiguration.clientId)
            #expect(SessionManager.shared.isLoggedOut)
            #expect(KeychainStore.token() == nil)
            #expect(TraktAPIProvider.source.token == nil)
            #expect(UserManager.shared.currentUser == nil)
        }

        @Test("Four 401s and an auth server that is down keep the session, silently")
        func refusedTokenWithAuthDownKeepsTheSession() async {
            TraktStub.on(.settings) { _, _ in .status(401) }
            TraktStub.on(.tokenRefresh) { _, _ in .status(503) }

            UserManager.shared.refreshSettings()
            #expect(await SessionTestBench.eventually { TraktStub.calls(to: .tokenRefresh).count == 1 })
            await SessionTestBench.quiet()

            #expect(TraktStub.log == Array(repeating: "settings \(accessToken)", count: 4) + ["refresh \(token.refreshToken)"])
            #expect(SessionManager.shared.token?.accessToken == accessToken)
            #expect(SessionTestBench.alertTitle == nil)
        }

        @Test("An HTTP 423 ends the session with the locked account alert")
        func lockedAccount() async {
            TraktStub.on(.settings) { _, _ in .status(423) }

            UserManager.shared.refreshSettings()

            #expect(await SessionTestBench.eventually { SessionTestBench.alertTitle == "Locked User Account" })
            await SessionTestBench.quiet()
            #expect(SessionManager.shared.isLoggedOut)
            #expect(SessionTestBench.alertCount == 1)
        }
    }
}

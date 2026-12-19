//
//  WakeUpTests.swift
//  TraktUserSessionTests
//
//  Created by Kevin Cador on 24/11/2026.
//  Copyright © Trakt. All rights reserved.
//

import Foundation
@testable import Rippple
import Testing

extension TraktUserSessionTests {
    /// What runs at launch and every time a window becomes active, and the token refresh it starts when the token is
    /// more than a day old.
    @Suite("Wake-up and token refresh")
    @MainActor
    struct WakeUp {
        private let accessToken = SessionTestBench.name("A")
        private let newAccessToken = SessionTestBench.name("B")

        init() async {
            await SessionTestBench.reset()
        }

        private var refreshToken: String {
            return "r-\(accessToken)"
        }

        @Test("Signed out, wake-up does nothing")
        func signedOut() async {
            let isLoggedIn = Box<Bool>()

            SessionManager.shared.wakeUp { isLoggedIn.value = $0 }
            await SessionTestBench.settle()

            #expect(isLoggedIn.value == false)
            #expect(TraktStub.calls.isEmpty)
        }

        @Test("A fresh token is not refreshed")
        func freshToken() async {
            SessionTestBench.signIn(accessToken)
            let isLoggedIn = Box<Bool>()

            SessionManager.shared.wakeUp { isLoggedIn.value = $0 }
            #expect(await SessionTestBench.eventually { !TraktStub.calls.isEmpty })
            await SessionTestBench.quiet()

            #expect(isLoggedIn.value == true)
            #expect(TraktStub.log == ["settings \(accessToken)"])
        }

        @Test("A due token is refreshed, saved, and the settings come with the new one")
        func dueToken() async {
            SessionTestBench.signIn(accessToken, isDue: true)
            TraktStub.on(.tokenRefresh) { [newAccessToken] _, _ in .status(200, body: TraktStub.tokenBody(newAccessToken)) }

            SessionManager.shared.wakeUp { _ in }

            #expect(await SessionTestBench.eventually { UserManager.shared.currentUser == SessionTestBench.profile(of: newAccessToken) })
            await SessionTestBench.quiet()
            #expect(TraktStub.log == ["refresh \(refreshToken)", "settings \(newAccessToken)"])
            #expect(SessionManager.shared.token?.accessToken == newAccessToken)
            #expect(KeychainStore.token()?.accessToken == newAccessToken)
            #expect(TraktAPIProvider.source.token == newAccessToken)
        }

        @Test("A request made during a refresh waits and leaves with the new token")
        func requestsWaitForTheRefresh() async {
            SessionTestBench.signIn(accessToken, isDue: true)
            TraktStub.on(.tokenRefresh) { [newAccessToken] _, _ in .status(200, body: TraktStub.tokenBody(newAccessToken), after: 0.4) }

            SessionManager.shared.wakeUp { _ in }
            #expect(await SessionTestBench.eventually { TraktStub.calls(to: .tokenRefresh).count == 1 })
            UserManager.shared.refreshSettings()
            await SessionTestBench.settle(for: 0.15)
            #expect(TraktStub.calls(to: .settings).isEmpty)

            #expect(await SessionTestBench.eventually { TraktStub.calls(to: .settings).count == 2 })
            await SessionTestBench.quiet()
            #expect(TraktStub.calls(to: .settings).allSatisfy { $0.bearer == newAccessToken })
        }

        @Test("Two wake-ups share one refresh and one settings fetch")
        func wakeUpsShareARefresh() async {
            SessionTestBench.signIn(accessToken, isDue: true)
            TraktStub.on(.tokenRefresh) { [newAccessToken] _, _ in .status(200, body: TraktStub.tokenBody(newAccessToken), after: 0.2) }
            let first = Box<Bool>()
            let second = Box<Bool>()

            SessionManager.shared.wakeUp { first.value = $0 }
            SessionManager.shared.wakeUp { second.value = $0 }

            #expect(await SessionTestBench.eventually { first.value == true && second.value == true })
            await SessionTestBench.quiet()
            #expect(TraktStub.log == ["refresh \(refreshToken)", "settings \(newAccessToken)"])
        }

        @Test("Two settings fetches refused at the same time share one token refresh")
        func refusalsShareARefresh() async {
            SessionTestBench.signIn(accessToken)
            TraktStub.on(.settings) { [accessToken] call, _ in
                call.bearer == accessToken ? .status(401, after: 0.05) : .status(200, body: TraktStub.settingsBody(for: call.bearer))
            }
            TraktStub.on(.tokenRefresh) { [newAccessToken] _, _ in .status(200, body: TraktStub.tokenBody(newAccessToken), after: 0.4) }
            let first = Box<Error?>()
            let second = Box<Error?>()

            UserManager.shared.refreshSettings { first.value = .some($0) }
            UserManager.shared.refreshSettings { second.value = .some($0) }

            #expect(await SessionTestBench.eventually { first.value != nil && second.value != nil })
            await SessionTestBench.quiet()
            #expect(first.value.flatMap { $0 } == nil)
            #expect(second.value.flatMap { $0 } == nil)
            #expect(TraktStub.calls(to: .settings).filter { $0.bearer == accessToken }.count == 8)
            #expect(TraktStub.calls(to: .tokenRefresh).count == 1)
            #expect(SessionManager.shared.token?.accessToken == newAccessToken)
        }

        // MARK: - A refresh that doesn't give a token

        @Test("A refused refresh token is kept quiet while the access token still works, and is never sent again")
        func refusedRefreshTokenIsRemembered() async {
            SessionTestBench.signIn(accessToken, isDue: true)
            TraktStub.on(.tokenRefresh) { _, _ in .status(400, body: TraktStub.invalidGrantBody) }

            SessionManager.shared.wakeUp { _ in }
            #expect(await SessionTestBench.eventually { TraktStub.calls(to: .settings).count == 1 })
            await SessionTestBench.quiet()
            SessionManager.shared.wakeUp { _ in }
            #expect(await SessionTestBench.eventually { TraktStub.calls(to: .settings).count == 2 })
            await SessionTestBench.quiet()

            #expect(TraktStub.log == ["refresh \(refreshToken)", "settings \(accessToken)", "settings \(accessToken)"])
            #expect(SessionManager.shared.token?.accessToken == accessToken)
            #expect(SessionTestBench.alertTitle == nil)
        }

        @Test("A refused refresh token and a refused access token end the session without asking again")
        func bothTokensRefused() async {
            SessionTestBench.signIn(accessToken, isDue: true)
            TraktStub.on(.tokenRefresh) { _, _ in .status(400, body: TraktStub.invalidGrantBody) }
            TraktStub.on(.settings) { _, _ in .status(401) }

            SessionManager.shared.wakeUp { _ in }

            #expect(await SessionTestBench.eventually { SessionTestBench.alertTitle == "Logged Out" })
            await SessionTestBench.quiet()
            #expect(TraktStub.log == ["refresh \(refreshToken)"] + Array(repeating: "settings \(accessToken)", count: 4) + ["revoke \(accessToken)"])
            #expect(SessionManager.shared.isLoggedOut)
        }

        @Test("An auth server that is down keeps both tokens, and the next wake-up tries again", arguments: [
            TraktStub.Answer.status(503),
            TraktStub.Answer.noAnswer(.cancelled),
            // Other OAuth errors say nothing about the refresh token.
            TraktStub.Answer.status(400, body: #"{"error":"invalid_request"}"#),
            TraktStub.Answer.status(401, body: #"{"error":"invalid_client"}"#)
        ])
        func failedRefreshIsTriedAgain(answer: TraktStub.Answer) async {
            SessionTestBench.signIn(accessToken, isDue: true)
            TraktStub.on(.tokenRefresh) { _, _ in answer }

            SessionManager.shared.wakeUp { _ in }
            #expect(await SessionTestBench.eventually { TraktStub.calls(to: .settings).count == 1 })
            await SessionTestBench.quiet()
            SessionManager.shared.wakeUp { _ in }
            #expect(await SessionTestBench.eventually { TraktStub.calls(to: .settings).count == 2 })
            await SessionTestBench.quiet()

            #expect(TraktStub.log == ["refresh \(refreshToken)", "settings \(accessToken)", "refresh \(refreshToken)", "settings \(accessToken)"])
            #expect(SessionManager.shared.token?.accessToken == accessToken)
            #expect(SessionTestBench.alertTitle == nil)
        }

        // MARK: - The settings after a refresh

        @Test("A new token refused four times ends the session, with no second refresh")
        func newTokenRefused() async {
            SessionTestBench.signIn(accessToken, isDue: true)
            TraktStub.on(.tokenRefresh) { [newAccessToken] _, _ in .status(200, body: TraktStub.tokenBody(newAccessToken)) }
            TraktStub.on(.settings) { _, _ in .status(401) }

            SessionManager.shared.wakeUp { _ in }

            #expect(await SessionTestBench.eventually { SessionTestBench.alertTitle == "Logged Out" })
            await SessionTestBench.quiet()
            #expect(TraktStub.log == ["refresh \(refreshToken)"] + Array(repeating: "settings \(newAccessToken)", count: 4) + ["revoke \(newAccessToken)"])
            #expect(KeychainStore.token() == nil)
        }

        @Test("After a refresh, a 503 on the settings is silent with a cached profile and keeps the new token")
        func settingsErrorAfterRefreshIsSilent() async {
            SessionTestBench.signIn(accessToken, isDue: true)
            TraktStub.on(.tokenRefresh) { [newAccessToken] _, _ in .status(200, body: TraktStub.tokenBody(newAccessToken)) }
            TraktStub.on(.settings) { _, _ in .status(503) }

            SessionManager.shared.wakeUp { _ in }
            #expect(await SessionTestBench.eventually { TraktStub.calls(to: .settings).count == 3 })
            await SessionTestBench.quiet()

            #expect(SessionTestBench.alertTitle == nil)
            #expect(KeychainStore.token()?.accessToken == newAccessToken)
        }

        @Test("After a refresh, a 503 on the settings shows the restore alert without a cached profile")
        func settingsErrorAfterRefreshWithoutProfile() async {
            SessionTestBench.signIn(accessToken, isDue: true, hasCachedProfile: false)
            TraktStub.on(.tokenRefresh) { [newAccessToken] _, _ in .status(200, body: TraktStub.tokenBody(newAccessToken)) }
            TraktStub.on(.settings) { _, _ in .status(503) }

            SessionManager.shared.wakeUp { _ in }

            #expect(await SessionTestBench.eventually { SessionTestBench.alertTitle == "Unable to Restore Session" })
            #expect(KeychainStore.token()?.accessToken == newAccessToken)
        }

        @Test("A refresh that answers after sign-out saves nothing and has its token revoked")
        func refreshAnswersAfterSignOut() async {
            SessionTestBench.signIn(accessToken, isDue: true)
            TraktStub.on(.tokenRefresh) { [newAccessToken] _, _ in .status(200, body: TraktStub.tokenBody(newAccessToken), after: 0.3) }

            SessionManager.shared.wakeUp { _ in }
            #expect(await SessionTestBench.eventually { TraktStub.calls(to: .tokenRefresh).count == 1 })
            SessionManager.shared.logout()

            #expect(await SessionTestBench.eventually { TraktStub.calls(to: .revoke).count == 2 })
            await SessionTestBench.quiet()
            #expect(TraktStub.log == ["refresh \(refreshToken)", "revoke \(accessToken)", "revoke \(newAccessToken)"])
            #expect(SessionManager.shared.isLoggedOut)
            #expect(KeychainStore.token() == nil)
            #expect(TraktAPIProvider.source.token == nil)
        }
    }
}

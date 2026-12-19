//
//  SignOutTests.swift
//  TraktUserSessionTests
//
//  Created by Kevin Cador on 24/11/2026.
//  Copyright © Trakt. All rights reserved.
//

import Foundation
@testable import Rippple
import Testing
import UIKit

extension TraktUserSessionTests {
    /// Signing out, and the answers that come back for a session that has ended or moved on to another token.
    @Suite("Sign-out and late answers")
    @MainActor
    struct SignOut {
        private let token: Token

        init() async {
            await SessionTestBench.reset()
            token = SessionTestBench.signIn(SessionTestBench.name("A"))
        }

        private var accessToken: String {
            return token.accessToken
        }

        @Test("Signing out revokes the token with the client ID and clears the session")
        func signOut() async {
            UIApplication.shared.switchToLogin()

            #expect(await SessionTestBench.eventually { TraktStub.calls(to: .revoke).count == 1 })
            #expect(TraktStub.log == ["revoke \(accessToken)"])
            #expect(TraktStub.calls(to: .revoke).first?.body["client_id"] == TraktAPIConfiguration.clientId)
            #expect(SessionManager.shared.isLoggedOut)
            #expect(KeychainStore.token() == nil)
            #expect(TraktAPIProvider.source.token == nil)
            #expect(UserManager.shared.currentUser == nil)
        }

        @Test("Signing out completes when Trakt can't revoke")
        func signOutWithAuthDown() async {
            TraktStub.on(.revoke) { _, _ in .status(503) }

            UIApplication.shared.switchToLogin()

            #expect(await SessionTestBench.eventually { TraktStub.calls(to: .revoke).count == 1 })
            #expect(SessionManager.shared.isLoggedOut)
            #expect(KeychainStore.token() == nil)
            #expect(UserManager.shared.currentUser == nil)
        }

        @Test("Settings that arrive after sign-out don't bring the profile back")
        func settingsArriveAfterSignOut() async {
            TraktStub.on(.settings) { call, _ in .status(200, body: TraktStub.settingsBody(for: call.bearer), after: 0.3) }
            let outcome = Box<Error?>()

            UserManager.shared.refreshSettings { outcome.value = .some($0) }
            #expect(await SessionTestBench.eventually { TraktStub.calls(to: .settings).count == 1 })
            SessionManager.shared.logout()
            await SessionTestBench.quiet()

            #expect(UserManager.shared.currentUser == nil)
            #expect(outcome.value == nil)
        }

        @Test("A refusal that arrives after sign-out raises no alert and refreshes nothing")
        func refusalArrivesAfterSignOut() async {
            TraktStub.on(.settings) { _, _ in .status(401, after: 0.2) }

            UserManager.shared.refreshSettings()
            #expect(await SessionTestBench.eventually { TraktStub.calls(to: .settings).count == 1 })
            SessionManager.shared.logout()
            await SessionTestBench.quiet()
            await SessionTestBench.settle()

            #expect(SessionTestBench.alertTitle == nil)
            #expect(TraktStub.calls(to: .tokenRefresh).isEmpty)
            #expect(TraktStub.calls(to: .revoke).count == 1)
        }

        @Test("A token replaced during the 401 tries is not refreshed a second time")
        func tokenReplacedDuringRetries() async {
            let dueToken = SessionTestBench.signIn(SessionTestBench.name("D"), isDue: true)
            let newAccessToken = SessionTestBench.name("E")
            UserManager.unauthorizedRetryDelays = [0.3, 0.3, 0.3]
            defer { UserManager.unauthorizedRetryDelays = SessionTestBench.unauthorizedRetryDelays }
            // The new token is refused three times, by whoever asks, before Trakt accepts it.
            let refusalsLeft = Counter(3)
            TraktStub.on(.settings) { call, _ in
                if call.bearer == newAccessToken, refusalsLeft.take() == false {
                    return .status(200, body: TraktStub.settingsBody(for: call.bearer))
                }
                return .status(401)
            }
            TraktStub.on(.tokenRefresh) { _, _ in .status(200, body: TraktStub.tokenBody(newAccessToken)) }

            UserManager.shared.refreshSettings()
            #expect(await SessionTestBench.eventually { TraktStub.calls(to: .settings).filter { $0.bearer == dueToken.accessToken }.count == 3 })
            SessionManager.shared.wakeUp { _ in }

            #expect(await SessionTestBench.eventually { UserManager.shared.currentUser == SessionTestBench.profile(of: newAccessToken) })
            await SessionTestBench.quiet()
            #expect(TraktStub.calls(to: .tokenRefresh).count == 1)
            #expect(SessionManager.shared.token?.accessToken == newAccessToken)
            #expect(TraktStub.calls(to: .revoke).isEmpty)
            #expect(SessionTestBench.alertTitle == nil)
        }
    }
}

/// Counts down from the stub's thread.
private final class Counter {
    private let lock = NSLock()
    private var left: Int

    init(_ count: Int) {
        left = count
    }

    /// Takes one, and says whether there was one to take.
    func take() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard left > 0 else { return false }
        left -= 1
        return true
    }
}

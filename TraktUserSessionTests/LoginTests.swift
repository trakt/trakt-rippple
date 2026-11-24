//
//  LoginTests.swift
//  TraktUserSessionTests
//
//  Created by Kevin Cador on 24/11/2026.
//  Copyright © Trakt. All rights reserved.
//

import Foundation
@testable import Rippple
import Testing

extension TraktUserSessionTests {
    /// A login from the moment Trakt's sign-in page hands back its code. The page itself needs a person.
    @Suite("Login")
    @MainActor
    struct Login {
        private let code = SessionTestBench.name("code")
        private let accessToken = SessionTestBench.name("B")

        init() async {
            await SessionTestBench.reset()
            TraktStub.on(.tokenExchange) { [accessToken] _, _ in .status(200, body: TraktStub.tokenBody(accessToken)) }
        }

        @Test("A login is kept once its settings arrive, and no other request can use the token before")
        func loginIsKept() async {
            let sharedTokenDuringCheck = Box<String?>()
            TraktStub.on(.settings) { call, _ in
                sharedTokenDuringCheck.value = .some(TraktAPIProvider.source.token)
                return .status(200, body: TraktStub.settingsBody(for: call.bearer))
            }
            let isLoggedIn = Box<Bool>()
            let codeVerifier = SessionTestBench.name("verifier")

            SessionManager.shared.exchangeCode(code, codeVerifier: codeVerifier) { isLoggedIn.value = $0 }

            #expect(await SessionTestBench.eventually { isLoggedIn.value == true })
            #expect(TraktStub.log == ["exchange \(code)", "settings \(accessToken)"])
            // Release builds sign in with PKCE: Trakt refuses the code without its verifier.
            let exchange = TraktStub.calls(to: .tokenExchange).first?.body
            #expect(exchange?["code_verifier"] == codeVerifier)
            #expect(exchange?["grant_type"] == "authorization_code")
            #expect(exchange?["client_id"] == TraktAPIConfiguration.clientId)
            #expect(exchange?["redirect_uri"] == TraktAPIConfiguration.callbackURL)
            #expect(sharedTokenDuringCheck.value == .some(nil))
            #expect(SessionManager.shared.token?.accessToken == accessToken)
            #expect(KeychainStore.token()?.accessToken == accessToken)
            #expect(TraktAPIProvider.source.token == accessToken)
            #expect(UserManager.shared.currentUser == SessionTestBench.profile(of: accessToken))
        }

        @Test("A code Trakt doesn't turn into a token fails the login and saves nothing", arguments: [
            TraktStub.Answer.status(503),
            TraktStub.Answer.noAnswer(.cancelled),
            TraktStub.Answer.status(200, body: "{}")
        ])
        func exchangeFails(answer: TraktStub.Answer) async {
            TraktStub.on(.tokenExchange) { _, _ in answer }
            let isLoggedIn = Box<Bool>()

            SessionManager.shared.exchangeCode(code, codeVerifier: nil) { isLoggedIn.value = $0 }

            #expect(await SessionTestBench.eventually { isLoggedIn.value == false })
            await SessionTestBench.quiet()
            #expect(TraktStub.log == ["exchange \(code)"])
            #expect(SessionManager.shared.isLoggedOut)
            #expect(KeychainStore.token() == nil)
        }

        @Test("A token that can't fetch the settings is revoked, and nothing is saved", arguments: [
            TraktStub.Answer.status(503),
            TraktStub.Answer.status(401),
            TraktStub.Answer.noAnswer(.cancelled)
        ])
        func settingsFail(answer: TraktStub.Answer) async {
            TraktStub.on(.settings) { _, _ in answer }
            let isLoggedIn = Box<Bool>()

            SessionManager.shared.exchangeCode(code, codeVerifier: nil) { isLoggedIn.value = $0 }

            #expect(await SessionTestBench.eventually { isLoggedIn.value == false })
            #expect(await SessionTestBench.eventually { TraktStub.calls(to: .revoke).count == 1 })
            await SessionTestBench.quiet()
            #expect(TraktStub.log.last == "revoke \(accessToken)")
            #expect(TraktStub.calls(to: .revoke).first?.body["client_id"] == TraktAPIConfiguration.clientId)
            #expect(TraktStub.calls(to: .settings).allSatisfy { $0.bearer == accessToken })
            #expect(SessionManager.shared.isLoggedOut)
            #expect(KeychainStore.token() == nil)
            #expect(TraktAPIProvider.source.token == nil)
            #expect(UserManager.shared.currentUser == nil)
        }

        @Test("Of two logins being checked, the first to pass is kept and the other is revoked")
        func twoLogins() async {
            let slowCode = SessionTestBench.name("slow")
            let otherAccessToken = SessionTestBench.name("C")
            TraktStub.on(.tokenExchange) { [accessToken] call, _ in
                .status(200, body: TraktStub.tokenBody(call.body["code"] == slowCode ? accessToken : otherAccessToken))
            }
            TraktStub.on(.settings) { [accessToken] call, _ in
                .status(200, body: TraktStub.settingsBody(for: call.bearer), after: call.bearer == accessToken ? 0.4 : 0)
            }

            SessionManager.shared.exchangeCode(slowCode, codeVerifier: nil) { _ in }
            SessionManager.shared.exchangeCode(code, codeVerifier: nil) { _ in }

            #expect(await SessionTestBench.eventually { TraktStub.calls(to: .revoke).count == 1 })
            await SessionTestBench.quiet()
            #expect(TraktStub.calls(to: .revoke).first?.body["token"] == accessToken)
            #expect(SessionManager.shared.token?.accessToken == otherAccessToken)
            #expect(TraktAPIProvider.source.token == otherAccessToken)
            #expect(UserManager.shared.currentUser == SessionTestBench.profile(of: otherAccessToken))
        }

        @Test("A login that passes while the app is signed in is revoked and changes nothing")
        func loginWhileSignedIn() async {
            let current = SessionTestBench.signIn(SessionTestBench.name("A"))

            SessionManager.shared.exchangeCode(code, codeVerifier: nil) { _ in }

            #expect(await SessionTestBench.eventually { TraktStub.calls(to: .revoke).count == 1 })
            await SessionTestBench.quiet()
            #expect(TraktStub.calls(to: .revoke).first?.body["token"] == accessToken)
            #expect(SessionManager.shared.token?.accessToken == current.accessToken)
            #expect(KeychainStore.token()?.accessToken == current.accessToken)
            #expect(TraktAPIProvider.source.token == current.accessToken)
            #expect(UserManager.shared.currentUser == SessionTestBench.profile(of: current.accessToken))
        }

        @Test("A wake-up while a login is being checked does nothing")
        func wakeUpDuringLogin() async {
            TraktStub.on(.settings) { call, _ in .status(200, body: TraktStub.settingsBody(for: call.bearer), after: 0.3) }
            let wokeUpLoggedIn = Box<Bool>()

            SessionManager.shared.exchangeCode(code, codeVerifier: nil) { _ in }
            #expect(await SessionTestBench.eventually { TraktStub.calls(to: .settings).count == 1 })
            SessionManager.shared.wakeUp { wokeUpLoggedIn.value = $0 }

            #expect(wokeUpLoggedIn.value == false)
            #expect(TraktAPIProvider.source.token == nil)
            #expect(await SessionTestBench.eventually { SessionManager.shared.token?.accessToken == accessToken })
            #expect(TraktStub.log == ["exchange \(code)", "settings \(accessToken)"])
        }
    }
}

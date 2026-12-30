//
//  SessionManager.swift
//  Rippple
//
//  Created by Kevin Cador on 05/11/2017.
//  Copyright © Trakt. All rights reserved.
//

import AuthenticationServices
import CryptoKit
import Foundation
import Moya
import Security
import UIKit

private enum TokenRefresh {
    case refreshed(Token)
    /// Trakt no longer accepts the refresh token.
    case rejected
    /// No usable answer from Trakt, so the refresh token is still the one to use.
    case failed(Error)
}

class SessionManager: NSObject {
    static let shared = SessionManager()

    private var authSession: ASWebAuthenticationSession!

    private var wakeUpCompletions = [(Bool) -> Void]()
    private var refreshCompletions = [(TokenRefresh) -> Void]()
    /// Trakt's refusal is final, so this one is never sent again.
    private var rejectedRefreshToken: String?
    private var isShowingRefreshMessage = false

    var token: Token? {
        didSet {
            guard let token = token else {
                TraktAPIProvider.source.token = nil
                KeychainStore.removeToken()
                UserManager.shared.logout()
                return
            }
            print("SessionManager - setting token (did set)")
            KeychainStore.setToken(token)
        }
    }

    var isLoggedIn: Bool {
        return token != nil
    }

    var isLoggedOut: Bool {
        return !isLoggedIn
    }

    override init() {
        if let retrievedToken = KeychainStore.token() {
            print("SessionManager - got token from keychain")
            token = retrievedToken
        } else {
            print("SessionManager - NO TOKEN FOUND!")
        }
    }

    func wakeUp(completion: @escaping (_ isLoggedIn: Bool) -> Void) {
        guard let token = token else {
            completion(false)
            return
        }
        TraktAPIProvider.source.token = token.accessToken
        guard token.createdAt.advanced(by: min(Double(token.expiresIn), 24 * 60 * 60)) < Date.now.timeIntervalSince1970 else {
            print("SessionManager - token didn't need a refresh, setting things up with the old token.")
            UserManager.shared.refreshSettings()
            completion(isLoggedIn)
            return
        }

        wakeUpCompletions.append(completion)
        guard wakeUpCompletions.count == 1 else { return }

        refresh(token) { [weak self] tokenRefresh in
            guard let self = self else { return }
            if self.isLoggedIn {
                if case .refreshed = tokenRefresh {
                    UserManager.shared.loadSettingsAfterTokenRefresh()
                } else {
                    // The token may still be accepted. If it isn't, the 401 asks for a refresh again.
                    UserManager.shared.refreshSettings()
                }
            }
            let completions = self.wakeUpCompletions
            self.wakeUpCompletions.removeAll()
            for completion in completions {
                completion(self.isLoggedIn)
            }
        }
    }

    /// For an access token Trakt refuses before it is due for a refresh. `completion` gets no error once the session
    /// has a new token to try, and is left out when the session ends.
    func refreshTokenAfterUnauthorized(completion: @escaping (_ error: Error?) -> Void) {
        guard let token = token else { return }
        refresh(token) { [weak self] tokenRefresh in
            guard let self = self, self.isLoggedIn else { return }
            switch tokenRefresh {
            case .refreshed:
                completion(nil)
            case .rejected:
                UIApplication.shared.switchToLogin401()
            case .failed(let error):
                completion(error)
            }
        }
    }

    /// Callers arriving while a refresh is running share its outcome: a second refresh with the same refresh token
    /// could invalidate the session. Requests carrying the old token are held by `TokenSource` until it ends.
    private func refresh(_ token: Token, completion: @escaping (TokenRefresh) -> Void) {
        guard token.refreshToken != rejectedRefreshToken else {
            completion(.rejected)
            return
        }
        refreshCompletions.append(completion)
        guard refreshCompletions.count == 1 else { return }

        TraktAPIProvider.source.beginRefresh()
        // Trakt replaces the refresh token as it answers, so the answer has to be saved even if the app is left
        // in the meantime.
        var backgroundTask = UIBackgroundTaskIdentifier.invalid
        let endBackgroundTask = {
            guard backgroundTask != .invalid else { return }
            UIApplication.shared.endBackgroundTask(backgroundTask)
            backgroundTask = .invalid
        }
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Trakt token refresh", expirationHandler: endBackgroundTask)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self = self, !self.refreshCompletions.isEmpty else { return }
            self.isShowingRefreshMessage = true
            SwiftMessages.show(message: String(localized: "Refreshing your session..."), style: .loading)
        }
        requestTokenRefresh(refreshToken: token.refreshToken) { [weak self] tokenRefresh in
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                if case .refreshed(let newToken) = tokenRefresh {
                    if self.token?.refreshToken == token.refreshToken {
                        self.token = newToken
                        TraktAPIProvider.source.token = newToken.accessToken
                    } else {
                        // The user logged out while the refresh was running, so nobody will use this token.
                        self.revoke(newToken)
                    }
                }
                if case .rejected = tokenRefresh {
                    self.rejectedRefreshToken = token.refreshToken
                }
                TraktAPIProvider.source.endRefresh()
                endBackgroundTask()
                if self.isShowingRefreshMessage {
                    self.isShowingRefreshMessage = false
                    SwiftMessages.hideLoading()
                }
                let completions = self.refreshCompletions
                self.refreshCompletions.removeAll()
                for completion in completions {
                    completion(tokenRefresh)
                }
            }
        }
    }

    func initiateTraktLogin(completion: @escaping (_ isLoggedIn: Bool) -> Void) {
        guard let callbackURL = URL(string: TraktAPIConfiguration.callbackURL),
              let authCallback = makeAuthCallback(for: callbackURL) else {
            completion(isLoggedIn)
            return
        }

        let codeVerifier: String?
        if TraktAPIConfiguration.secretId.isEmpty {
            guard let verifier = makeCodeVerifier() else {
                completion(isLoggedIn)
                return
            }
            codeVerifier = verifier
        } else {
            codeVerifier = nil
        }

        guard let authURL = makeAuthorizationURL(codeVerifier: codeVerifier) else {
            completion(isLoggedIn)
            return
        }

        authSession = ASWebAuthenticationSession(url: authURL,
                                                 callback: authCallback) { [weak self] callback, error in
            guard let self = self else { return }
            guard error == nil, let successURL = callback else {
                print("ASWebAuthenticationSession error \(String(describing: error))")
                completion(self.isLoggedIn)
                return
            }
            guard successURL.scheme == callbackURL.scheme,
                  successURL.host == callbackURL.host,
                  successURL.port == callbackURL.port,
                  successURL.path == callbackURL.path,
                  let code = URLComponents(url: successURL, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "code" })?.value,
                  !code.isEmpty else {
                completion(self.isLoggedIn)
                return
            }

            self.exchangeCode(code, codeVerifier: codeVerifier, completion: completion)
        }
        authSession.presentationContextProvider = AppManager.shared
        authSession.prefersEphemeralWebBrowserSession = true
        if !authSession.start() {
            completion(isLoggedIn)
        }
    }

    /// The part of a login that follows the web sheet.
    func exchangeCode(_ code: String, codeVerifier: String?, completion: @escaping (_ isLoggedIn: Bool) -> Void) {
        TraktAPIProvider.noRatingProvider.request(.token(code: code, codeVerifier: codeVerifier),
                                                  callbackQueue: .global(qos: .userInitiated)) { [weak self] result in
            var newToken: Token?
            switch result {
            case .success(let moyaResponse):
                print("Token request status code \(moyaResponse.statusCode)")
                do {
                    let response = try moyaResponse.filterSuccessfulStatusCodes()
                    newToken = try response.map(Token.self)
                } catch {
                    print("Token request JSON mapping failed! \(error)")
                }
            case .failure(let error):
                print("Token request failure \(error)")
            }
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                guard let newToken = newToken else {
                    completion(self.isLoggedIn)
                    return
                }
                self.completeLogin(with: newToken, completion: completion)
            }
        }
    }

    /// The token is only kept, and only reaches other requests, once it has fetched the user's settings. A login that
    /// can't complete leaves nothing to clean up.
    private func completeLogin(with newToken: Token, completion: @escaping (_ isLoggedIn: Bool) -> Void) {
        UserManager.shared.loadSettingsAfterLogin(accessToken: newToken.accessToken) { [weak self] settings in
            guard let self = self else { return }
            // A login from another window may have opened the app while this one waited.
            if let settings = settings, self.isLoggedOut {
                self.token = newToken
                TraktAPIProvider.source.token = newToken.accessToken
                UserManager.shared.apply(settings)
            } else {
                self.revoke(newToken)
            }
            completion(self.isLoggedIn)
        }
    }

    func logout() {
        guard let token = token else { return }
        revoke(token)
        self.token = nil
    }

    private func revoke(_ token: Token) {
        TraktAPIProvider.noRatingProvider.request(.revoke(token: token.accessToken),
                                                  callbackQueue: .global(qos: .userInitiated)) { result in
            switch result {
            case .success(let moyaResponse):
                print("Revoke request status code \(moyaResponse.statusCode)")
            case .failure(let error):
                print("Revoke request failure \(error)")
            }
        }
    }
}

// MARK: - Trakt login configuration

extension SessionManager {
    private func makeAuthCallback(for callbackURL: URL) -> ASWebAuthenticationSession.Callback? {
        guard let host = callbackURL.host, !host.isEmpty else { return nil }

        #if DEBUG
        // Contributors can use their own Trakt client secret with the ripl:// callback.
        if !TraktAPIConfiguration.secretId.isEmpty {
            guard callbackURL.scheme == "ripl" else {
                print("SessionManager - Debug login with a client secret requires a ripl:// callback.")
                return nil
            }
            print("SessionManager - login with client secret and custom scheme 🧪")
            return .customScheme("ripl")
        }
        #endif

        // Team Debug builds and all Release builds use PKCE with an HTTPS callback.
        guard TraktAPIConfiguration.secretId.isEmpty,
              callbackURL.scheme == "https" else {
            print("SessionManager - PKCE login requires an empty client secret and an HTTPS callback.")
            return nil
        }
        print("SessionManager - login with PKCE and https:// callback ✅")
        return .https(host: host, path: callbackURL.path)
    }

    private func makeAuthorizationURL(codeVerifier: String?) -> URL? {
        var components = URLComponents(string: "\(TraktAPIConfiguration.authBaseURL)/oauth/authorize")
        var queryItems = [
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: TraktAPIConfiguration.clientId),
            URLQueryItem(name: "redirect_uri", value: TraktAPIConfiguration.callbackURL)
        ]
        if let codeVerifier = codeVerifier {
            let codeChallenge = base64URLEncoded(Data(SHA256.hash(data: Data(codeVerifier.utf8))))
            queryItems.append(URLQueryItem(name: "code_challenge", value: codeChallenge))
            queryItems.append(URLQueryItem(name: "code_challenge_method", value: "S256"))
        }
        components?.queryItems = queryItems
        return components?.url
    }
}

// MARK: Helpers

extension SessionManager {
    private func makeCodeVerifier() -> String? {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { return nil }
        return base64URLEncoded(Data(bytes))
    }

    private func base64URLEncoded(_ data: Data) -> String {
        return data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private func requestTokenRefresh(refreshToken: String, completion: @escaping (TokenRefresh) -> Void) {
        print("SessionManager - refreshing token (API call)")
        TraktAPIProvider.noRatingProvider.request(.refresh(refreshToken: refreshToken),
                                                  callbackQueue: .global(qos: .userInitiated)) { result in
            do {
                let response = try result.get().filterSuccessfulStatusCodes()
                try completion(.refreshed(response.map(Token.self)))
            } catch {
                print("Refresh token request failed! \(error)")
                // Any other OAuth error leaves the refresh token untouched, a misconfigured client for one.
                let oauthError = try? (error as? MoyaError)?.response?.mapString(atKeyPath: "error")
                completion(oauthError == "invalid_grant" ? .rejected : .failed(error))
            }
        }
    }
}

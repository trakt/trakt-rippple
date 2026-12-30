//
//  UserManager.swift
//  Rippple
//
//  Created by Kevin Cador on 12/11/2017.
//  Copyright © Trakt. All rights reserved.
//

import Foundation
import Moya
import Receiver
import UIKit

let (onSettingsChangedTransmitter, onSettingsChangedReceiver) = Receiver<Settings?>.make(with: .warm(upTo: 1))
let (onVIPChangedTransmitter, onVIPChangedReceiver) = Receiver<Bool>.make(with: .hot)
let (onUserLoggedOutTransmitter, onUserLoggedOutReceiver) = Receiver<Bool>.make(with: .hot)

extension URL {
    func slurmified() -> URL {
        if let slurm = UserManager.shared.slurm {
            return appending(queryItems: [URLQueryItem(name: "slurm", value: slurm)])
        } else {
            return self
        }
    }
}

enum SettingsError: Error {
    /// Trakt refused the token.
    case unauthorized
    /// No answer from Trakt, or one that isn't the settings.
    case failed(Error)
}

final class UserManager {
    static let shared = UserManager()

    var currentUser: User?

    private weak var settingsErrorAlert: UIAlertController?

    /// Trakt can refuse a token it has just issued for a moment, so a 401 is tried again before it counts.
    static var unauthorizedRetryDelays: [TimeInterval] = [1, 2, 3]

    fileprivate var slurm: String? {
        return settings?.account.slurm
    }

    private var settings: Settings? {
        didSet {
            guard let settings = settings else {
                currentUser = nil
                UserDefaults.standard.removeObject(forKey: "Rippple.currentUser")
                UserDefaults.standard.synchronize()
                onSettingsChangedTransmitter.broadcast(nil)
                return
            }
            currentUser = settings.user
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            if let user = try? encoder.encode(settings.user) {
                UserDefaults.standard.set(user, forKey: "Rippple.currentUser")
                UserDefaults.standard.synchronize()
            }
            if settings != oldValue {
                onSettingsChangedTransmitter.broadcast(settings)
            }

            // check for new VIP status
            if oldValue?.user.isTraktVIP != settings.user.isTraktVIP {
                onVIPChangedTransmitter.broadcast(settings.user.isTraktVIP)
            }
        }
    }

    var currentUserCanWatchOnlyOnce: Bool {
        return settings?.browsing.watchOnlyOnce ?? false
    }

    /// The country Trakt uses for the user's watch now services.
    var currentUserWatchNowCountry: String? {
        return settings?.browsing.watchNow?.country
    }

    var currentUserCanComment: Bool {
        return settings?.permissions.commenting ?? false
    }

    var currentUserListLimit: Int {
        return settings?.limits.list.count ?? 0
    }

    /// Falls back to the limits Trakt enforces when saving a smart list.
    var currentUserSmartListLimit: Int {
        return settings?.limits.savedFilters?.count ?? (isCurrentVIP ? 100 : 5)
    }

    var currentUserNotesLimit: Int {
        return settings?.limits.notes.itemCount ?? 0
    }

    private init() {
        let decoder = JSONDecoder()
        if let data = UserDefaults.standard.data(forKey: "Rippple.currentUser"),
           let user = try? decoder.decode(User.self, from: data) {
            currentUser = user
        }
    }

    func startManaging() {}

    /// After a login. The request carries the new token itself, which no other request sees yet. The settings come
    /// back unpublished, so the login can be kept before `apply(_:)` opens the app with them.
    func loadSettingsAfterLogin(accessToken: String, completion: @escaping (_ settings: Settings?) -> Void) {
        fetchSettings(.loginSettings(accessToken: accessToken)) { result, _ in
            completion(try? result.get())
        }
    }

    func apply(_ settings: Settings) {
        self.settings = settings
    }

    /// After a token refresh. The new token is already saved, so only its refusal ends the session: any other
    /// failure waits for the next time the app comes forward. `completion` is left out of the endings that show
    /// their own alert.
    func loadSettingsAfterTokenRefresh(completion: ((_ error: Error?) -> Void)? = nil) {
        fetchSettings { [weak self] result, accessToken in
            guard let self = self, self.isFromCurrentSession(accessToken) else { return }
            switch result {
            case .success(let settings):
                self.settings = settings
                completion?(nil)
            case .failure(.unauthorized):
                UIApplication.shared.switchToLogin401()
            case .failure(.failed(let error)):
                self.settingsNotLoaded(error, completion: completion)
            }
        }
    }

    /// Keeps the user's info current. Nothing is shown here: a caller acting for the user reports the outcome.
    func refreshSettings(completion: ((_ error: Error?) -> Void)? = nil) {
        fetchSettings { [weak self] result, accessToken in
            guard let self = self, self.isFromCurrentSession(accessToken) else { return }
            switch result {
            case .success(let settings):
                self.settings = settings
                completion?(nil)
            case .failure(.unauthorized):
                SessionManager.shared.refreshTokenAfterUnauthorized { [weak self] error in
                    guard let self = self else { return }
                    if let error = error {
                        self.settingsNotLoaded(error, completion: completion)
                    } else {
                        self.loadSettingsAfterTokenRefresh(completion: completion)
                    }
                }
            case .failure(.failed(let error)):
                self.settingsNotLoaded(error, completion: completion)
            }
        }
    }

    /// An answer only counts while the token that got it is still the session's. The user may have signed out, or
    /// the token been replaced, while it was on its way; a replaced token always comes with its own settings load.
    private func isFromCurrentSession(_ accessToken: String?) -> Bool {
        guard let accessToken = accessToken else { return false }
        return accessToken == SessionManager.shared.token?.accessToken
    }

    /// The app waits for a current user before it opens, so a failure has to offer a way out until there is one.
    private func settingsNotLoaded(_ error: Error, completion: ((_ error: Error?) -> Void)?) {
        guard currentUser == nil else {
            completion?(error)
            return
        }
        promptShowSettingsError(error: error)
    }

    func logout() {
        settings = nil
        onUserLoggedOutTransmitter.broadcast(true)
    }

    /// `accessToken` is the one the answer belongs to.
    private func fetchSettings(_ service: TraktAPIService = .settings,
                               retryAttempt: Int = 0,
                               retriedAccessToken: String? = nil,
                               completion: @escaping (_ result: Result<Settings, SettingsError>, _ accessToken: String?) -> Void) {
        let currentAccessToken = TraktAPIProvider.source.token
        TraktAPIProvider.provider.request(service,
                                          callbackQueue: DispatchQueue.global(qos: .userInitiated)) { [weak self] result in
            let fetched: Result<Settings, SettingsError>
            // A request held during a token refresh leaves with the new token, so the one it carried is read back.
            var sentRequest = (try? result.get())?.request
            if case .failure(let error) = result {
                sentRequest = error.response?.request
            }
            let accessToken = sentRequest?.value(forHTTPHeaderField: "Authorization")?.replacingOccurrences(of: "Bearer ", with: "")
                ?? currentAccessToken
            switch result {
            case .success(let moyaResponse):
                print("Fetch Settings status code (retry attempt: \(retryAttempt)): \(moyaResponse.statusCode)")
                if moyaResponse.statusCode == 401 {
                    // The tries are for one token. Once another one answers, it has its own settings load with its
                    // own tries, so this sequence ends as the old token's.
                    if let retriedAccessToken = retriedAccessToken, retriedAccessToken != accessToken {
                        DispatchQueue.main.async {
                            completion(.failure(.unauthorized), retriedAccessToken)
                        }
                        return
                    }
                    let retryDelays = UserManager.unauthorizedRetryDelays
                    if retryAttempt < retryDelays.count {
                        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + retryDelays[retryAttempt]) { [weak self] in
                            guard let self = self else { return }
                            self.fetchSettings(service, retryAttempt: retryAttempt + 1, retriedAccessToken: accessToken, completion: completion)
                        }
                        return
                    }
                    fetched = .failure(.unauthorized)
                } else {
                    do {
                        let response = try moyaResponse.filterSuccessfulStatusCodes()
                        fetched = try .success(response.map(Settings.self, using: TraktAPIProvider.decoder))
                    } catch {
                        print("Settings request JSON mapping failed! \(error)")
                        fetched = .failure(.failed(error))
                    }
                }
            case .failure(let error):
                print("Settings request failed! \(error)")
                fetched = .failure(.failed(error))
            }
            DispatchQueue.main.async {
                completion(fetched, accessToken)
            }
        }
    }

    private func promptShowSettingsError(error: Error) {
        // Launch asks for the settings twice, and both requests can fail.
        if let alert = settingsErrorAlert, alert.presentingViewController != nil, !alert.isBeingDismissed { return }
        let alert = UIAlertController(title: String(localized: "Unable to Restore Session"),
                                      message: String(format: NSLocalizedString("An error occurred when restoring your session with Trakt.\nYou can ‘Retry‘ now, ‘Sign Out‘ or get more information on Trakt's Status page or from Trakt Support.\n\n%@", comment: ""), "\(error.localizedDescription)"),
                                      preferredStyle: .alert)

        alert.addAction(UIAlertAction(title: String(localized: "Trakt Status"), style: .default, handler: { _ in
            if let url = URL(string: "https://status.trakt.tv"),
               UIApplication.shared.canOpenURL(url) {
                UIApplication.shared.open(url)
            }
        }))

        alert.addAction(UIAlertAction(title: String(localized: "Trakt Support"), style: .default, handler: { _ in
            if let url = URL(string: "https://support.trakt.tv"),
               UIApplication.shared.canOpenURL(url) {
                UIApplication.shared.open(url)
            }
        }))

        let retry = UIAlertAction(title: String(localized: "Retry Now"), style: .default) { [weak self] _ in
            guard let self = self else { return }
            self.refreshSettings { [weak self] error in
                guard let self = self, let error = error else { return }
                self.promptShowSettingsError(error: error)
            }
        }
        alert.addAction(retry)

        let signOut = UIAlertAction(title: String(localized: "Sign Out"), style: .destructive) { _ in
            DispatchQueue.main.async {
                UIApplication.shared.switchToLogin()
            }
        }
        alert.addAction(signOut)

        UIApplication.shared.present(alert)
        settingsErrorAlert = alert
    }

    func isCurrent(user: User) -> Bool {
        if let currentUser = currentUser {
            return currentUser == user
        }
        return false
    }

    var isCurrentVIP: Bool {
        guard let currentUser = currentUser else { return false }
        return currentUser.isVip ?? false || currentUser.isVipEp ?? false || currentUser.isVipOg ?? false
    }

    /// Profiles need a signed-in viewer: without a token Trakt only returns the newest 25 items of each list.
    /// Shows the login prompt when nobody is signed in.
    func canOpenProfiles() -> Bool {
        guard currentUser == nil else { return true }
        onNeedsToShowLoginTransmitter.broadcast(true)
        return false
    }

    func canAccessStats(for user: User?) -> Bool {
        if isCurrentVIP { return true }
        guard let user = user else { return false }
        return !user.isCurrentUser && !user.isPrivate && user.isTraktVIP
    }

    var coverImageURL: URL? {
        guard let settings = settings else { return nil }
        return settings.account.coverImageURL
    }
}

extension User {
    var isCurrentUser: Bool {
        return UserManager.shared.isCurrent(user: self)
    }
}

extension CommentModel {
    var isOwnComment: Bool {
        return UserManager.shared.isCurrent(user: comment.user)
    }
}

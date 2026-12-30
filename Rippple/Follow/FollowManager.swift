//
//  FollowManager.swift
//  Rippple
//
//  Created by Kevin Cador on 11/01/2018.
//  Copyright © Trakt. All rights reserved.
//

import Foundation
import Receiver
import TinyStorage

final class FollowManager {
    private let disposeBag = DisposeBag()

    private var lastRefreshedUser: User?

    private init() {}

    /// Values restored at launch already match the cache, so they skip re-storing it.
    private var isRestoringFromCache = false
    /// Counts the sign-outs, so a list is only kept for the session that asked for it.
    private var sessionCount = 0

    private func loadCachedFollowing() {
        isRestoringFromCache = true
        defer { isRestoringFromCache = false }

        if let array = TinyStorage.cache.retrieve(type: [User].self, forKey: "FollowManager.following") {
            following = array
        }
    }

    func setup() {
        // Settings load at every launch; only a different signed-in user needs a new fetch.
        lastRefreshedUser = UserManager.shared.currentUser
        loadCachedFollowing()

        applicationLifecycleReceiver.listen { applicationLifecycle in
            switch applicationLifecycle {
            case .didFinishLaunching:
                break
            case .didBecomeActive(let time):
                if time > 3600 {
                    self.refreshFollowing()
                }
            case .didEnterBackground:
                break
            }
        }.disposed(by: disposeBag)

        onSettingsChangedReceiver.listen { settings in
            guard settings?.user != self.lastRefreshedUser else { return }
            self.lastRefreshedUser = settings?.user
            self.refreshFollowing()
        }.disposed(by: disposeBag)

        onUserLoggedOutReceiver.listen { [weak self] _ in
            guard let self = self else { return }
            self.sessionCount += 1
            self.following.removeAll()
            self.pendingFollowing.removeAll()
        }.disposed(by: disposeBag)

        refreshFollowing()
    }

    static let shared = FollowManager()

    let (onFollowingChangedTransmitter, onFollowingChangedReceiver) = Receiver<[User]>.make(with: .hot)
    let (onPendingFollowingChangedTransmitter, onPendingFollowingChangedReceiver) = Receiver<[User]>.make(with: .hot)

    private var following = [User]() {
        didSet {
            if isRestoringFromCache == false, following != oldValue {
                if following.isEmpty {
                    TinyStorage.cache.remove(key: "FollowManager.following")
                } else {
                    TinyStorage.cache.store(following, forKey: "FollowManager.following")
                }
            }
            onFollowingChangedTransmitter.broadcast(following)
        }
    }

    private var pendingFollowing = [User]() {
        didSet {
            onPendingFollowingChangedTransmitter.broadcast(pendingFollowing)
        }
    }

    var followingCount: Int {
        return following.count
    }

    var pendingFollowingCount: Int {
        return pendingFollowing.count
    }

    var allFollowing: [User] {
        return following
    }

    func following(at index: Int) -> User {
        return following[index]
    }

    func pendingFollowing(at index: Int) -> User {
        return pendingFollowing[index]
    }

    func followed(user: User) -> Bool {
        return following.contains(user)
    }

    func isPendingFollowing(user: User) -> Bool {
        return pendingFollowing.contains(user)
    }

    func unfollow(user: User) {
        TraktAPIProvider.provider.request(.unfollow(slug: user.slug), callbackQueue: .global(qos: .userInitiated)) { result in
            DispatchQueue.main.async {
                switch result {
                case .success:
                    SwiftMessages.show(message: String(format: NSLocalizedString("👍 @%@ unfollowed", comment: ""), "\(user.slug)"))
                case .failure(let error):
                    SwiftMessages.show(message: String(localized: "😓 Unfollow failed"), style: .error(error))
                }
            }
            self.refreshFollowing()
        }
    }

    func follow(user: User) {
        func add(user: User) {
            if following.firstIndex(of: user) == nil {
                following.insert(user, at: 0)
            }
        }

        func remove(user: User) {
            if let index = following.firstIndex(of: user) {
                following.remove(at: index)
            }
        }

        if followed(user: user) {
            // Remove it from the list directly
            remove(user: user)
            TraktAPIProvider.provider.request(.unfollow(slug: user.slug), callbackQueue: .global(qos: .userInitiated)) { result in
                DispatchQueue.main.async {
                    switch result {
                    case .success:
                        remove(user: user)
                        SwiftMessages.show(message: String(format: NSLocalizedString("👍 @%@ unfollowed", comment: ""), "\(user.slug)"))
                    case .failure(let error):
                        add(user: user)
                        SwiftMessages.show(message: String(localized: "😓 Unfollow failed"), style: .error(error))
                    }
                }
            }
        } else {
            // Add it to the list directly
            add(user: user)
            TraktAPIProvider.provider.request(.follow(slug: user.slug), callbackQueue: .global(qos: .userInitiated)) { result in
                DispatchQueue.main.async {
                    switch result {
                    case .success:
                        add(user: user)
                        SwiftMessages.show(message: String(format: NSLocalizedString("👍 @%@ followed", comment: ""), "\(user.slug)"))
                    case .failure(let error):
                        remove(user: user)
                        SwiftMessages.show(message: String(localized: "😓 Follow failed"), style: .error(error))
                    }
                }
            }
        }
    }
}

private extension FollowManager {
    private func refreshFollowing() {
        if SessionManager.shared.isLoggedOut {
            return
        }
        let sessionCount = sessionCount

        TraktAPIProvider.provider.request(.following(slug: nil),
                                          callbackQueue: DispatchQueue.global(qos: .utility)) { result in
            switch result {
            case .success(let moyaResponse):
                do {
                    let response = try moyaResponse.filterSuccessfulStatusCodes()
                    let following = try response.map([Follow].self, using: TraktAPIProvider.decoder).reversed().map { $0.user }
                    DispatchQueue.main.async {
                        guard sessionCount == self.sessionCount else { return }
                        self.following = following
                    }
                } catch {
                    print("Following request JSON mapping failed! \(error)")
                }
            case .failure(let error):
                print("Following request failure \(error)")
            }
        }

        TraktAPIProvider.provider.request(.pendingFollowing,
                                          callbackQueue: DispatchQueue.global(qos: .utility)) { result in
            switch result {
            case .success(let moyaResponse):
                do {
                    let response = try moyaResponse.filterSuccessfulStatusCodes()
                    let pendingFollowing = try response.map([Follow].self, using: TraktAPIProvider.decoder).reversed().map { $0.user }
                    DispatchQueue.main.async {
                        guard sessionCount == self.sessionCount else { return }
                        self.pendingFollowing = pendingFollowing
                    }
                } catch {
                    print("Pending following request JSON mapping failed! \(error)")
                }
            case .failure(let error):
                print("Pending following request failure \(error)")
            }
        }
    }
}

extension User {
    var isFollowing: Bool {
        return FollowManager.shared.followed(user: self)
    }
}

extension String {
    private static let slugSafeCharacters = CharacterSet(charactersIn: "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz-")

    public func slugify() -> String {
        var result: String?

        if let latin = applyingTransform(StringTransform("Any-Latin; Latin-ASCII; Lower;"), reverse: false) {
            let urlComponents = latin.components(separatedBy: String.slugSafeCharacters.inverted)
            let joined = urlComponents.filter { $0 != "" }.joined(separator: "-").lowercased()
            if let regex = try? NSRegularExpression(pattern: "-+", options: []) {
                let range = NSRange(location: 0, length: joined.utf16.count)
                result = regex.stringByReplacingMatches(in: joined, options: [], range: range, withTemplate: "-")
            } else {
                // fallback
                result = joined.replacingOccurrences(of: "---", with: "-").replacingOccurrences(of: "--", with: "-")
            }
        }

        if let result = result {
            if result.count > 0 {
                return result
            }
        }

        return self
    }
}

extension String {
    private static let hashtagSafeCharacters = CharacterSet(charactersIn: "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz_")

    public func hashtagify() -> String {
        var result: String?

        if let latin = applyingTransform(StringTransform("Any-Latin; Latin-ASCII; Lower;"), reverse: false) {
            let urlComponents = latin.components(separatedBy: String.hashtagSafeCharacters.inverted)
            result = urlComponents.filter { $0 != "" }.map { $0.capitalizingFirstLetter() }
                .joined(separator: "")
        }

        if let result = result {
            if result.count > 0 {
                return "#\(result)"
            }
        }

        return self
    }
}

extension String {
    func capitalizingFirstLetter() -> String {
        return prefix(1).capitalized + dropFirst()
    }
}

//
//  HiddenMediaManager.swift
//  Rippple
//
//  Created by Kevin Cador on 12/07/2020.
//  Copyright © Trakt. All rights reserved.
//

import Foundation
import Receiver
import TinyStorage
import UIKit

let (onShowsHiddenFromProgressMediaChangedTransmitter, onShowsHiddenFromProgressMediaChangedReceiver) = Receiver<[MediaModel]>.make(with: .warm(upTo: 1))
let (onShowsHiddenFromCalendarMediaChangedTransmitter, onShowsHiddenFromCalendarMediaChangedReceiver) = Receiver<[MediaModel]>.make(with: .warm(upTo: 1))
let (onMoviesHiddenFromCalendarMediaChangedTransmitter, onMoviesHiddenFromCalendarMediaChangedReceiver) = Receiver<[MediaModel]>.make(with: .warm(upTo: 1))
let (onUsersHiddenFromCommentsChangedTransmitter, onUsersHiddenFromCommentsChangedReceiver) = Receiver<[User]>.make(with: .warm(upTo: 1))
let (onShowsDroppedMediaChangedTransmitter, onShowsDroppedMediaChangedReceiver) = Receiver<[HiddenShow]>.make(with: .warm(upTo: 1))
let (onRewatchingShowsChangedTransmitter, onRewatchingShowsChangedReceiver) = Receiver<[Show]>.make(with: .warm(upTo: 1))

final class HiddenMediaManager {
    private let disposeBag = DisposeBag()

    private var lastRefreshedUser: User?

    private init() {}

    private var lastShowsCheck: Date = .now
    /// Lists restored at launch already match the cache, so they skip re-reading and re-storing it.
    private var isRestoringFromCache = false

    private func loadCachedItems() {
        isRestoringFromCache = true
        defer { isRestoringFromCache = false }

        if let array = TinyStorage.cache.retrieve(type: [MediaModel].self, forKey: "HiddenMediaManager.hiddenMediaList") {
            showsHiddenFromProgressMediaList = array
        }

        if let array = TinyStorage.cache.retrieve(type: [MediaModel].self, forKey: "HiddenMediaManager.showsHiddenFromCalendarMediaList") {
            showsHiddenFromCalendarMediaList = array
        }

        if let array = TinyStorage.cache.retrieve(type: [MediaModel].self, forKey: "HiddenMediaManager.moviesHiddenFromCalendarMediaList") {
            moviesHiddenFromCalendarMediaList = array
        }

        if let array = TinyStorage.cache.retrieve(type: [User].self, forKey: "HiddenMediaManager.usersHiddenFromCommentsList") {
            usersHiddenFromCommentsList = array
        }

        if let array = TinyStorage.cache.retrieve(type: [HiddenShow].self, forKey: "HiddenMediaManager.showsDroppedList") {
            showsDroppedList = array
        }

        if let array = TinyStorage.cache.retrieve(type: [MediaModel].self, forKey: "HiddenMediaManager.rewatchingShowsMediaList") {
            rewatchingShowsMediaList = array
        }
    }

    func setup() {
        // Settings load at every launch; only a different signed-in user needs a new fetch.
        lastRefreshedUser = UserManager.shared.currentUser
        loadCachedItems()

        onUserLoggedOutReceiver.listen { [weak self] _ in
            guard let self = self else { return }
            self.lastShowsCheck = .now
            self.showsHiddenFromProgressSet.removeAll()
            self.seasonsHiddenFromProgressSet.removeAll()
            self.rewatchingShowsSet.removeAll()

            // Nil, not empty: the next account's lists must count as new even when empty, or the drop check never hears they loaded.
            self.showsHiddenFromProgressMediaList = nil
            onShowsHiddenFromProgressMediaChangedTransmitter.broadcast([])
            self.showsHiddenFromCalendarMediaList = []
            self.moviesHiddenFromCalendarMediaList = []
            self.usersHiddenFromCommentsList = []
            self.showsDroppedList = nil
            onShowsDroppedMediaChangedTransmitter.broadcast([])
            self.rewatchingShowsMediaList = []

            TinyStorage.cache.remove(key: "HiddenMediaManager.hiddenMediaList")
            TinyStorage.cache.remove(key: "HiddenMediaManager.showsHiddenFromCalendarMediaList")
            TinyStorage.cache.remove(key: "HiddenMediaManager.moviesHiddenFromCalendarMediaList")
            TinyStorage.cache.remove(key: "HiddenMediaManager.usersHiddenFromCommentsList")
            TinyStorage.cache.remove(key: "HiddenMediaManager.showsDroppedList")
            TinyStorage.cache.remove(key: "HiddenMediaManager.rewatchingShowsMediaList")
        }.disposed(by: disposeBag)

        onLastDroppedShowActivitiesChangedReceiver.listen { _ in
            self.refreshDroppedShows()
        }.disposed(by: disposeBag)

        onLastHiddenShowActivitiesChangedReceiver.listen { lastShowsActivities in
            if self.lastShowsCheck < lastShowsActivities.hiddenAt {
                self.lastShowsCheck = .now
                self.refreshHiddenShowsFromProgress()
                self.refreshRewatchingShows()
            }
        }.disposed(by: disposeBag)

        onRewatchingChangedReceiver.listen { _ in
            self.refreshRewatchingShows()
        }.disposed(by: disposeBag)

        onLastHiddenUsersFromCommentsActivitiesChangedReceiver.listen { _ in
            self.refreshHiddenUsersFromComments()
        }.disposed(by: disposeBag)

        applicationLifecycleReceiver.listen { applicationLifecycle in
            switch applicationLifecycle {
            case .didFinishLaunching:
                break
            case .didBecomeActive(let time):
                if time > 3600 {
                    self.refreshRewatchingShows()
                    self.refreshHiddenShowsFromCalendar()
                    self.refreshHiddenMoviesFromCalendar()
                }
            case .didEnterBackground:
                break
            }
        }.disposed(by: disposeBag)

        onSettingsChangedReceiver.listen { settings in
            guard settings?.user != self.lastRefreshedUser else { return }
            self.lastRefreshedUser = settings?.user
            self.refresh()
        }.disposed(by: disposeBag)

        refresh()
    }

    static let shared = HiddenMediaManager()

    func refresh() {
        lastShowsCheck = .now
        refreshHiddenShowsFromProgress()
        refreshRewatchingShows()
        refreshHiddenShowsFromCalendar()
        refreshHiddenMoviesFromCalendar()
        refreshHiddenUsersFromComments()
        refreshDroppedShows()
    }

    fileprivate var showsHiddenFromProgressSet = Set<Int64>()
    fileprivate var seasonsHiddenFromProgressSet = Set<Int64>()
    private var showsHiddenFromProgressMediaList: [MediaModel]? {
        didSet {
            guard let showsHiddenFromProgressMediaList = showsHiddenFromProgressMediaList else { return }
            if showsHiddenFromProgressMediaList == oldValue { return }

            if !isRestoringFromCache,
               let array = TinyStorage.cache.retrieve(type: [MediaModel].self, forKey: "HiddenMediaManager.hiddenMediaList"),
               array != showsHiddenFromProgressMediaList {
                for season in Set(showsHiddenFromProgressMediaList).symmetricDifference(Set(oldValue ?? [MediaModel]())).filter({ $0.season != nil }) {
                    ProgressManager.shared.refreshProgress(for: season.show!)
                }
            }

            seasonsHiddenFromProgressSet = Set(showsHiddenFromProgressMediaList.compactMap { $0.season?.identifiers.trakt })
            showsHiddenFromProgressSet = Set(showsHiddenFromProgressMediaList.compactMap { $0.showShow?.identifiers.trakt })
            onShowsHiddenFromProgressMediaChangedTransmitter.broadcast(showsHiddenFromProgressMediaList)

            guard !isRestoringFromCache else { return }
            TinyStorage.cache.store(showsHiddenFromProgressMediaList, forKey: "HiddenMediaManager.hiddenMediaList")
        }
    }

    var showsHiddenFromProgressCount: Int {
        return showsHiddenFromProgressSet.count
    }

    fileprivate var rewatchingShowsSet = Set<Int64>()
    private var rewatchingShowsMediaList: [MediaModel]? {
        didSet {
            guard let rewatchingShowsMediaList = rewatchingShowsMediaList else { return }
            if rewatchingShowsMediaList == oldValue { return }

            let rewatchingShows = rewatchingShowsMediaList.compactMap { $0.showShow }
            rewatchingShowsSet = Set(rewatchingShows.compactMap { $0.identifiers.trakt })
            onRewatchingShowsChangedTransmitter.broadcast(rewatchingShows)
            guard !isRestoringFromCache else { return }
            TinyStorage.cache.store(rewatchingShowsMediaList, forKey: "HiddenMediaManager.rewatchingShowsMediaList")
        }
    }

    func missingRewatchingShows(excluding watchedShows: Set<Int64>) -> [Show] {
        let missingRewatchingShows = rewatchingShowsSet.subtracting(watchedShows)
        guard missingRewatchingShows.isEmpty == false else { return [Show]() }

        return rewatchingShowsMediaList?.compactMap { mediaModel in
            guard let show = mediaModel.showShow,
                  let traktId = show.identifiers.trakt,
                  missingRewatchingShows.contains(traktId) else { return nil }

            return show
        } ?? [Show]()
    }

    var showsHiddenFromCalendarMediaList: [MediaModel]? {
        didSet {
            guard let showsHiddenFromCalendarMediaList = showsHiddenFromCalendarMediaList else { return }
            if showsHiddenFromCalendarMediaList == oldValue { return }
            onShowsHiddenFromCalendarMediaChangedTransmitter.broadcast(showsHiddenFromCalendarMediaList)
            guard !isRestoringFromCache else { return }
            TinyStorage.cache.store(showsHiddenFromCalendarMediaList, forKey: "HiddenMediaManager.showsHiddenFromCalendarMediaList")
        }
    }

    var showsDroppedList: [HiddenShow]? {
        didSet {
            guard let showsDroppedList = showsDroppedList else { return }
            if showsDroppedList == oldValue { return }
            onShowsDroppedMediaChangedTransmitter.broadcast(showsDroppedList)
            guard !isRestoringFromCache else { return }
            TinyStorage.cache.store(showsDroppedList, forKey: "HiddenMediaManager.showsDroppedList")
        }
    }

    var moviesHiddenFromCalendarMediaList: [MediaModel]? {
        didSet {
            guard let moviesHiddenFromCalendarMediaList = moviesHiddenFromCalendarMediaList else { return }
            if moviesHiddenFromCalendarMediaList == oldValue { return }
            onMoviesHiddenFromCalendarMediaChangedTransmitter.broadcast(moviesHiddenFromCalendarMediaList)
            guard !isRestoringFromCache else { return }
            TinyStorage.cache.store(moviesHiddenFromCalendarMediaList, forKey: "HiddenMediaManager.moviesHiddenFromCalendarMediaList")
        }
    }

    var usersHiddenFromCommentsList: [User]? {
        didSet {
            guard let usersHiddenFromCommentsList = usersHiddenFromCommentsList else { return }
            if usersHiddenFromCommentsList == oldValue { return }
            onUsersHiddenFromCommentsChangedTransmitter.broadcast(usersHiddenFromCommentsList)
            guard !isRestoringFromCache else { return }
            TinyStorage.cache.store(usersHiddenFromCommentsList, forKey: "HiddenMediaManager.usersHiddenFromCommentsList")
        }
    }
}

private extension HiddenMediaManager {
    private func refreshHiddenShowsFromProgress(pageInfo: PageInfo = PageInfo.firstPage(with: 250), hiddenMedia: [MediaItem] = [MediaItem]()) {
        if SessionManager.shared.isLoggedOut {
            return
        }
        TraktAPIProvider.provider.request(.hidden(section: .progressWatched,
                                                  type: nil,
                                                  extended: .full,
                                                  pageInfo: pageInfo),
                                          callbackQueue: DispatchQueue.global(qos: .utility)) { result in
            switch result {
            case .success(let moyaResponse):
                do {
                    let response = try moyaResponse.filterSuccessfulStatusCodes()

                    let items = try response.map([MediaItem].self, using: TraktAPIProvider.decoder)

                    if let response = response.response,
                       let pageInfo = PageInfo(headers: response.allHeaderFields)?.nextPage {
                        DispatchQueue.main.async {
                            if pageInfo.page <= pageInfo.pageCount {
                                self.refreshHiddenShowsFromProgress(pageInfo: pageInfo, hiddenMedia: hiddenMedia + items)
                            } else {
                                self.showsHiddenFromProgressMediaList = (hiddenMedia + items)
                                    .sorted { ($0.hiddenAt ?? .distantPast) > ($1.hiddenAt ?? .distantPast) }
                                    .map { MediaModel(item: $0) }
                            }
                        }
                    }
                } catch {
                    print("refreshHiddenShowsFromProgress request JSON mapping failed! \(error)")
                }
            case .failure(let error):
                print("refreshHiddenShowsFromProgress request failure \(error)")
            }
        }
    }

    private func refreshRewatchingShows(pageInfo: PageInfo = PageInfo.firstPage(with: 250), rewatchingMedia: [MediaItem] = [MediaItem]()) {
        if SessionManager.shared.isLoggedOut {
            return
        }
        TraktAPIProvider.provider.request(.hidden(section: .progressWatchedReset,
                                                  type: .show,
                                                  extended: .full,
                                                  pageInfo: pageInfo),
                                          callbackQueue: DispatchQueue.global(qos: .utility)) { result in
            switch result {
            case .success(let moyaResponse):
                do {
                    let response = try moyaResponse.filterSuccessfulStatusCodes()

                    let items = try response.map([MediaItem].self, using: TraktAPIProvider.decoder)

                    if let response = response.response,
                       let pageInfo = PageInfo(headers: response.allHeaderFields)?.nextPage {
                        DispatchQueue.main.async {
                            if pageInfo.page <= pageInfo.pageCount {
                                self.refreshRewatchingShows(pageInfo: pageInfo, rewatchingMedia: rewatchingMedia + items)
                            } else {
                                self.rewatchingShowsMediaList = (rewatchingMedia + items)
                                    .sorted { ($0.hiddenAt ?? .distantPast) > ($1.hiddenAt ?? .distantPast) }
                                    .map { MediaModel(item: $0) }
                            }
                        }
                    }
                } catch {
                    print("refreshRewatchingShows request JSON mapping failed! \(error)")
                }
            case .failure(let error):
                print("refreshRewatchingShows request failure \(error)")
            }
        }
    }

    private func refreshDroppedShows(pageInfo: PageInfo = PageInfo.firstPage(with: 250), droppedMedia: [HiddenShow] = [HiddenShow]()) {
        if SessionManager.shared.isLoggedOut {
            return
        }
        TraktAPIProvider.provider.request(.hidden(section: .dropped,
                                                  type: .show,
                                                  extended: .full,
                                                  pageInfo: pageInfo),
                                          callbackQueue: DispatchQueue.global(qos: .utility)) { result in
            switch result {
            case .success(let moyaResponse):
                do {
                    let response = try moyaResponse.filterSuccessfulStatusCodes()

                    let items = try response.map([HiddenShow].self, using: TraktAPIProvider.decoder)

                    if let response = response.response,
                       let pageInfo = PageInfo(headers: response.allHeaderFields)?.nextPage {
                        DispatchQueue.main.async {
                            if pageInfo.page <= pageInfo.pageCount {
                                self.refreshDroppedShows(pageInfo: pageInfo, droppedMedia: droppedMedia + items)
                            } else {
                                self.showsDroppedList = droppedMedia + items
                            }
                        }
                    }
                } catch {
                    print("refreshDroppedShows request JSON mapping failed! \(error)")
                }
            case .failure(let error):
                print("refreshDroppedShows request failure \(error)")
            }
        }
    }

    private func refreshHiddenShowsFromCalendar(pageInfo: PageInfo = PageInfo.firstPage(with: 250), hiddenMedia: [MediaModel] = [MediaModel]()) {
        if SessionManager.shared.isLoggedOut {
            return
        }
        TraktAPIProvider.provider.request(.hidden(section: .calendar,
                                                  type: .show,
                                                  extended: nil,
                                                  pageInfo: pageInfo),
                                          callbackQueue: DispatchQueue.global(qos: .utility)) { result in
            switch result {
            case .success(let moyaResponse):
                do {
                    let response = try moyaResponse.filterSuccessfulStatusCodes()

                    let items = try response.map([MediaItem].self, using: TraktAPIProvider.decoder).map { MediaModel(item: $0) }

                    if let response = response.response,
                       let pageInfo = PageInfo(headers: response.allHeaderFields)?.nextPage {
                        DispatchQueue.main.async {
                            if pageInfo.page <= pageInfo.pageCount {
                                self.refreshHiddenShowsFromCalendar(pageInfo: pageInfo, hiddenMedia: hiddenMedia + items)
                            } else {
                                self.showsHiddenFromCalendarMediaList = hiddenMedia + items
                            }
                        }
                    }
                } catch {
                    print("refreshHiddenShowsFromCalendar request JSON mapping failed! \(error)")
                }
            case .failure(let error):
                print("refreshHiddenShowsFromCalendar request failure \(error)")
            }
        }
    }

    private func refreshHiddenMoviesFromCalendar(pageInfo: PageInfo = PageInfo.firstPage(with: 250), hiddenMedia: [MediaModel] = [MediaModel]()) {
        if SessionManager.shared.isLoggedOut {
            return
        }
        TraktAPIProvider.provider.request(.hidden(section: .calendar,
                                                  type: .movie,
                                                  extended: nil,
                                                  pageInfo: pageInfo),
                                          callbackQueue: DispatchQueue.global(qos: .utility)) { result in
            switch result {
            case .success(let moyaResponse):
                do {
                    let response = try moyaResponse.filterSuccessfulStatusCodes()

                    let items = try response.map([MediaItem].self, using: TraktAPIProvider.decoder).map { MediaModel(item: $0) }

                    if let response = response.response,
                       let pageInfo = PageInfo(headers: response.allHeaderFields)?.nextPage {
                        DispatchQueue.main.async {
                            if pageInfo.page <= pageInfo.pageCount {
                                self.refreshHiddenMoviesFromCalendar(pageInfo: pageInfo, hiddenMedia: hiddenMedia + items)
                            } else {
                                self.moviesHiddenFromCalendarMediaList = hiddenMedia + items
                            }
                        }
                    }
                } catch {
                    print("refreshHiddenMoviesFromCalendar request JSON mapping failed! \(error)")
                }
            case .failure(let error):
                print("refreshHiddenMoviesFromCalendar request failure \(error)")
            }
        }
    }

    private func refreshHiddenUsersFromComments(pageInfo: PageInfo = PageInfo.firstPage(with: 250), hiddenMedia: [User] = [User]()) {
        if SessionManager.shared.isLoggedOut {
            return
        }
        TraktAPIProvider.provider.request(.hidden(section: .comments,
                                                  type: .user,
                                                  extended: nil,
                                                  pageInfo: pageInfo),
                                          callbackQueue: DispatchQueue.global(qos: .utility)) { result in
            switch result {
            case .success(let moyaResponse):
                do {
                    let response = try moyaResponse.filterSuccessfulStatusCodes()

                    let items = try response.map([BlockedUser].self, using: TraktAPIProvider.decoder).map { $0.user }

                    if let response = response.response,
                       let pageInfo = PageInfo(headers: response.allHeaderFields)?.nextPage {
                        DispatchQueue.main.async {
                            if pageInfo.page <= pageInfo.pageCount {
                                self.refreshHiddenUsersFromComments(pageInfo: pageInfo, hiddenMedia: hiddenMedia + items)
                            } else {
                                self.usersHiddenFromCommentsList = hiddenMedia + items
                            }
                        }
                    }
                } catch {
                    print("refreshHiddenUsersFromComments request JSON mapping failed! \(error)")
                }
            case .failure(let error):
                print("refreshHiddenUsersFromComments request failure \(error)")
            }
        }
    }
}

extension Show {
    var isHiddenFromProgress: Bool {
        guard let traktId = identifiers.trakt else { return false }
        return HiddenMediaManager.shared.showsHiddenFromProgressSet.contains(traktId)
    }

    var isHiddenFromCalendar: Bool {
        return HiddenMediaManager.shared.showsHiddenFromCalendarMediaList?.contains(mediaModel) == true
    }

    var isRewatching: Bool {
        guard let traktId = identifiers.trakt else { return false }
        return HiddenMediaManager.shared.rewatchingShowsSet.contains(traktId)
    }
}

extension Movie {
    var isHiddenFromCalendar: Bool {
        return HiddenMediaManager.shared.moviesHiddenFromCalendarMediaList?.contains(mediaModel) == true
    }
}

extension Season {
    var isHiddenFromProgress: Bool {
        guard let traktId = identifiers.trakt else { return false }
        return HiddenMediaManager.shared.seasonsHiddenFromProgressSet.contains(traktId)
    }
}

extension MediaModel {
    var isHiddenFromProgress: Bool {
        switch self {
        case .movie:
            return false
        case .show(let show):
            return show.isHiddenFromProgress
        case .episode:
            return false
        case .season(let season, _):
            return season.isHiddenFromProgress
        case .list:
            return false
        case .showProgress:
            return false
        }
    }
}

final class HiddenImageView: UIImageView {
    private let disposeBag = DisposeBag()

    var media: MediaModel? {
        didSet {
            isHidden = !(media?.isHiddenFromProgress ?? false)
            invalidateCellIntrinsicContentSize()
        }
    }

    override func awakeFromNib() {
        super.awakeFromNib()

        onShowsHiddenFromProgressMediaChangedReceiver.hotOnly().listen { [weak self] _ in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.isHidden = !(self.media?.isHiddenFromProgress ?? false)
                self.invalidateCellIntrinsicContentSize()
            }
        }.disposed(by: disposeBag)
    }
}

//
//  DroppedShowsManager.swift
//  Rippple
//
//  Created by Kevin Cador on 27/02/2024.
//  Copyright © Trakt. All rights reserved.
//

import Foundation
import Receiver
import TinyStorage
import UIKit

let (onDroppedShowsChangedTransmitter, onDroppedShowsChangedReceiver) = Receiver<[MediaModel]>.make(with: .warm(upTo: 1))

private struct DroppedShow: Codable, Hashable {
    let show: Show
    let droppedDate: Date
}

private enum DropVerdict {
    case dropped(since: Date)
    case notDropped
    /// The data at hand can't tell: keep the current state until full progress decides.
    case undecided
}

final class DroppedShowsManager {
    private let disposeBag = DisposeBag()
    private let stateLock = NSLock()

    private init() {}

    static let shared = DroppedShowsManager()

    static let droppedShowsMonthsKey = "GeneralSettings.droppedShowsMonths"
    static let droppedShowsMonthsChoices = [3, 6, 12]
    private static let legacyDroppedShowsKey = "GeneralSettings.droppedshows"
    /// A sixth of the 15,780,000 s that six months used to be, so the 6-month list doesn't move.
    private static let secondsPerMonth: TimeInterval = 2630000

    static var droppedShowsMonths: Int {
        let months = UserDefaults.standard.integer(forKey: droppedShowsMonthsKey)
        return droppedShowsMonthsChoices.contains(months) ? months : 6
    }

    private var dropInterval: TimeInterval {
        TimeInterval(DroppedShowsManager.droppedShowsMonths) * DroppedShowsManager.secondsPerMonth
    }

    /// The old on/off toggle is dropped: everyone starts on the 6-month default.
    static func migrateLegacySetting() {
        UserDefaults.standard.removeObject(forKey: legacyDroppedShowsKey)
    }

    private var debouncedTransmit: Debouncer!

    private var droppedShows = [DroppedShow]()
    private var hiddenShows: [MediaModel]?
    private var manuallyDroppedShows: [HiddenShow]?
    private var droppedShowsSet = Set<Show>()

    func setup() {
        DroppedShowsManager.migrateLegacySetting()

        debouncedTransmit = Debouncer(delay: 0.3) { [weak self] in
            guard let self = self else { return }
            self.rebuildDroppedShowsSet()
            self.transmit()
        }

        if let array = TinyStorage.cache.retrieve(type: [DroppedShow].self, forKey: "DroppedShowsManager.droppedShows") {
            withStateLock {
                updateDroppedShows(storesInCache: false) { droppedShows in
                    droppedShows = array
                }
            }
        }

        onUserLoggedOutReceiver.listen { [weak self] _ in
            guard let self = self else { return }
            self.withStateLock {
                self.updateDroppedShows { droppedShows in
                    droppedShows.removeAll()
                }
                self.hiddenShows = nil
                self.manuallyDroppedShows = nil
                self.droppedShowsSet.removeAll()
            }
            TinyStorage.cache.remove(key: "DroppedShowsManager.droppedShows")
            self.debouncedTransmit.fireNow()
        }.disposed(by: disposeBag)

        onShowsHiddenFromProgressMediaChangedReceiver.listen { [weak self] hiddenShows in
            guard let self = self else { return }
            self.withStateLock {
                self.hiddenShows = hiddenShows
            }
            self.debouncedTransmit.fireNow()
        }.disposed(by: disposeBag)

        onShowsDroppedMediaChangedReceiver.listen { [weak self] manuallyDroppedShows in
            guard let self = self else { return }
            self.withStateLock {
                self.manuallyDroppedShows = manuallyDroppedShows
            }
            self.debouncedTransmit.fireNow()
        }.disposed(by: disposeBag)

        onProgressCacheChangedReceiver.listen { [weak self] showShowProgress in
            guard let self = self else { return }
            self.checkDropped(progress: showShowProgress)
        }.disposed(by: disposeBag)

        onProgressCacheHitReceiver.listen { [weak self] showShowProgress in
            guard let self = self else { return }
            self.checkDropped(progress: showShowProgress)
        }.disposed(by: disposeBag)

        toWatchDroppedPeriodChangedReceiver.listen { [weak self] _ in
            guard let self = self else { return }
            self.recheckToWatchShows()
        }.disposed(by: disposeBag)
    }

    private var hasRequiredState: Bool {
        withStateLock { hiddenShows != nil && manuallyDroppedShows != nil }
    }

    private func checkDropped(progress: ShowShowProgress) {
        guard hasRequiredState else { return }
        apply(verdict(for: progress.show, progress: progress.showProgress), to: progress.show)
    }

    /// Decides from up_next before To Watch asks for progress, so a dropped show never costs a /progress call.
    func checkDropped(show: Show, upNext: UpNextProgress) {
        guard hasRequiredState else { return }
        apply(verdict(for: show, upNext: upNext), to: show)
    }

    /// After a period change: decides again from up_next or progress already known, without any request.
    private func recheckToWatchShows() {
        guard let shows = EpisodeToWatchManager.shared.shows else { return }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self = self, self.hasRequiredState else { return }
            var verdicts = [(show: Show, verdict: DropVerdict)]()
            for show in shows {
                guard let showId = show.identifiers.trakt else { continue }
                let knownProgress = ProgressManager.shared.knownProgress(showId: showId)
                var showVerdict = DropVerdict.undecided
                if let summary = ProgressManager.shared.upNextSummary(showId: showId), summary.isNewer(than: knownProgress) {
                    showVerdict = self.verdict(for: show, upNext: summary)
                }
                if case .undecided = showVerdict, let knownProgress = knownProgress {
                    showVerdict = self.verdict(for: show, progress: knownProgress)
                }
                verdicts.append((show, showVerdict))
            }
            // One write for the whole list: a period change can flip dozens of shows.
            self.withStateLock {
                self.updateDroppedShows { droppedShows in
                    for (show, verdict) in verdicts {
                        switch verdict {
                        case .dropped(let since):
                            if droppedShows.contains(where: { $0.show == show }) == false {
                                droppedShows.append(DroppedShow(show: show, droppedDate: since))
                            }
                        case .notDropped:
                            droppedShows.removeAll(where: { $0.show == show })
                        case .undecided:
                            break
                        }
                    }
                }
            }
        }
    }

    private func verdict(for show: Show, progress: ShowProgress) -> DropVerdict {
        return verdict(for: show,
                       lastWatchedAt: progress.lastWatchedAt,
                       isRewatching: progress.nextToRewatch != nil,
                       nextEpisode: progress.nextEpisodeToWatch)
    }

    private func verdict(for show: Show, upNext: UpNextProgress) -> DropVerdict {
        guard !upNext.nextEpisodeIsBeforeLastWatched else { return .undecided }
        // up_next has no rewatch episode: a started rewatch is left to /progress.
        return verdict(for: show,
                       lastWatchedAt: upNext.lastWatchedAt,
                       isRewatching: upNext.resetAt == nil ? false : nil,
                       nextEpisode: upNext.nextEpisode)
    }

    /// `isRewatching` is nil when the source can't tell.
    private func verdict(for show: Show, lastWatchedAt: Date?, isRewatching: Bool?, nextEpisode: Episode?) -> DropVerdict {
        guard let lastWatchedAt = lastWatchedAt else { return .notDropped }

        if show.isCompleted || show.isPinned || show.isHiddenFromProgress || show.isManuallyDropped {
            return .notDropped
        }

        let cutoff = Date.now.addingTimeInterval(-dropInterval)
        guard lastWatchedAt < cutoff else { return .notDropped }

        guard let isRewatching = isRewatching else { return .undecided }
        if isRewatching { return .notDropped }

        if let nextEpisode = nextEpisode,
           nextEpisode.number > 1, // not a premiere
           nextEpisode.episodeType != .midSeasonPremiere,
           let firstAired = nextEpisode.firstAired,
           firstAired < cutoff {
            return .dropped(since: lastWatchedAt)
        }
        return .notDropped
    }

    private func apply(_ verdict: DropVerdict, to show: Show) {
        switch verdict {
        case .dropped(let since):
            addDroppedShow(show, droppedDate: since)
        case .notDropped:
            removeDroppedShow(show)
        case .undecided:
            break
        }
    }

    private func withStateLock<T>(_ work: () -> T) -> T {
        stateLock.lock()
        defer { stateLock.unlock() }
        return work()
    }

    private func removeDroppedShow(_ show: Show) {
        withStateLock {
            updateDroppedShows { droppedShows in
                droppedShows.removeAll(where: { $0.show == show })
            }
        }
    }

    private func addDroppedShow(_ show: Show, droppedDate: Date) {
        withStateLock {
            guard hiddenShows != nil, manuallyDroppedShows != nil else { return }
            guard droppedShows.contains(where: { $0.show == show }) == false else { return }
            updateDroppedShows { droppedShows in
                droppedShows.append(DroppedShow(show: show,
                                                droppedDate: droppedDate))
            }
        }
    }

    /// Must be called while holding `stateLock`.
    private func updateDroppedShows(storesInCache: Bool = true, _ update: (inout [DroppedShow]) -> Void) {
        let oldShows = droppedShows
        update(&droppedShows)
        guard Set(oldShows) != Set(droppedShows) else { return }
        if storesInCache {
            TinyStorage.cache.store(droppedShows, forKey: "DroppedShowsManager.droppedShows")
        }
        // Right away, so To Watch's filter just after a verdict sees it; the broadcast stays debounced.
        droppedShowsSet = makeDroppedShowsSet()
        debouncedTransmit.call()
    }

    private func transmit() {
        onDroppedShowsChangedTransmitter.broadcast(droppedShowsModels)
    }

    private func rebuildDroppedShowsSet() {
        withStateLock {
            droppedShowsSet = makeDroppedShowsSet()
        }
    }

    /// Must be called while holding `stateLock`.
    private func makeDroppedShowsSet() -> Set<Show> {
        var set = Set(droppedShows.map(\.show))
        if let manuallyDroppedShows = manuallyDroppedShows {
            for item in manuallyDroppedShows {
                set.insert(item.show)
            }
        }
        return set
    }

    func isDropped(show: Show) -> Bool {
        return withStateLock { droppedShowsSet.contains(show) }
    }

    var droppedShowsModels: [MediaModel] {
        let (manuallyDroppedShows, droppedShows) = withStateLock {
            (self.manuallyDroppedShows, self.droppedShows)
        }

        var allDropped = [DroppedShow]()
        if let manuallyDroppedShows = manuallyDroppedShows {
            allDropped = manuallyDroppedShows.compactMap { DroppedShow(show: $0.show,
                                                                       droppedDate: $0.hiddenAt) }
        }
        allDropped.append(contentsOf: droppedShows)
        return allDropped.sorted { $0.droppedDate > $1.droppedDate }.compactMap { $0.show.mediaModel }
    }

    var droppedShowsCount: Int {
        return droppedShowsModels.count
    }
}

extension Show {
    var isDropped: Bool {
        DroppedShowsManager.shared.isDropped(show: self)
    }

    fileprivate var isManuallyDropped: Bool {
        return HiddenMediaManager.shared.showsDroppedList?.contains { $0.show == self } == true
    }

    func drop() {
        guard let traktId = identifiers.trakt else { return }

        SwiftMessages.show(message: String(localized: "Dropping Show..."), style: .loading)

        TraktAPIProvider.provider.request(.hideShow(section: .dropped,
                                                    id: traktId),
                                          callbackQueue: DispatchQueue.global(qos: .utility)) { result in
            switch result {
            case .success(let moyaResponse):
                do {
                    let response = try moyaResponse.filterSuccessfulStatusCodes()

                    print("Drop Show successful \(response)")

                    DispatchQueue.main.async {
                        HiddenMediaManager.shared.refresh()
                        SwiftMessages.show(message: String(localized: "⏹️ Dropped"))
                    }
                } catch {
                    DispatchQueue.main.async {
                        SwiftMessages.show(message: String(localized: " 😓 An error occurred"), style: .error(error))
                    }
                }
            case .failure(let error):
                DispatchQueue.main.async {
                    SwiftMessages.show(message: String(localized: " 😓 An error occurred"), style: .error(error))
                }
            }
        }
    }
}

final class DroppedImageView: UIImageView {
    private let disposeBag = DisposeBag()

    var media: MediaModel? {
        didSet {
            update()
        }
    }

    private func update() {
        if media?.show?.isManuallyDropped == false {
            image = UIImage(systemName: "minus.arrow.trianglehead.counterclockwise")
        } else {
            image = UIImage(systemName: "minus.circle")
        }
        isHidden = !(media?.show?.isDropped ?? false)
        invalidateCellIntrinsicContentSize()
    }

    override func awakeFromNib() {
        super.awakeFromNib()

        onDroppedShowsChangedReceiver.hotOnly().listen { [weak self] _ in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.update()
            }
        }.disposed(by: disposeBag)
    }
}

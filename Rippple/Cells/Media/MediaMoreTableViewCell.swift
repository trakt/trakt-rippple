//
//  MediaMoreTableViewCell.swift
//  Rippple
//
//  Created by Kevin Cador on 19/08/2017.
//  Copyright © Trakt. All rights reserved.
//

import Receiver
import UIKit

protocol MediaMoreTableViewCellDelegate: AnyObject {
    func cell(_ cell: MediaMoreTableViewCell, didSelect season: Season)
}

final class MediaMoreTableViewCell: TintedCanvasTableViewCell, UICollectionViewDataSource, UICollectionViewDelegate {
    private let disposeBag = DisposeBag()

    @IBOutlet var title: UILabel!
    @IBOutlet var subtitle: UILabel!
    @IBOutlet var subtitle2: UILabel!
    @IBOutlet var progress: ShowProgressBar!

    @IBOutlet var seasonsCollectionView: UICollectionView!

    weak var delegate: MediaMoreTableViewCellDelegate?

    private var seasons: [Season] = [] {
        didSet {
            seasonsCollectionView.reloadData()
        }
    }

    /*

     Returning Series · Loading...
     Loading...
     Loading...
     ——————————————————————

     Returning Series · 2 seasons (~10h 36m)
     11 of 13 episodes watched (~9h 6m)
     2 episodes (~1h 30m) left to watch
     ——————————————————————

     Returning Series · 2 seasons (~10h 36m)
     13 of 13 episodes watched
     You're up-to-date!
     ——————————————————————

     Returning Series · 45 seasons (~480h)
     173 of 683 episodes watched (~120h)
     510 episodes left to watch, 173 behind
     ——————————————————————

     Ended · 1 season (~10h 36m)
     13 of 13 episodes watched
     You've watched all episodes!
     ——————————————————————

     */

    override func awakeFromNib() {
        super.awakeFromNib()

        seasonsCollectionView.register(UINib(nibName: "SeasonButtonCollectionViewCell", bundle: nil), forCellWithReuseIdentifier: "season")

        onProgressCacheChangedReceiver.listen { [weak self] progress in
            guard let self = self else { return }
            if progress.show == self.show {
                Task {
                    let progress = progress.showProgress

                    let seasons = await self.fetchSeasons()

                    var numberOfSeason = 0
                    var episodesWatched = 0
                    var episodesWatchedTime = 0
                    var totalEpisodes = 0
                    var totalEpisodesTime = 0
                    var episodesToWatch = 0
                    var episodesToWatchTime = 0

                    for season in progress.seasons where season.number != 0 {
                        let theSeason = seasons?.first { $0.number == season.number }
                        numberOfSeason += 1
                        for episode in season.episodes {
                            let theEpisode = theSeason?.episodes?.first { $0.number == episode.number }
                            let theEpisodeRuntime = theEpisode?.runtime ?? self.show.runtime ?? 0
                            if episode.completed {
                                episodesWatched += 1
                                episodesWatchedTime += theEpisodeRuntime
                            } else {
                                episodesToWatch += 1
                                episodesToWatchTime += theEpisodeRuntime
                            }
                            totalEpisodes += 1
                            totalEpisodesTime += theEpisodeRuntime
                        }
                    }
                    let behind = progress.toRewatchCount > 0 ? 0 : progress.behind
                    DispatchQueue.main.async {
                        self.updateTitleWith(numberOfSeason: numberOfSeason,
                                             hours: totalEpisodesTime / 60,
                                             minutes: totalEpisodesTime % 60)
                        self.updateSubtitleWith(episodesWatched: episodesWatched,
                                                totalEpisodes: totalEpisodes,
                                                hours: episodesWatchedTime / 60,
                                                minutes: episodesWatchedTime % 60)
                        self.updateSubtitle2With(episodesToWatch: episodesToWatch,
                                                 behind: behind,
                                                 hours: episodesToWatchTime / 60,
                                                 minutes: episodesToWatchTime % 60)
                        self.invalidateIntrinsicContentSize()
                    }
                }
            }
        }.disposed(by: disposeBag)
    }

    var show: Show! {
        didSet {
            title.text = "\([show.status?.capitalized.localizedMediaMetadata, String(localized: "Loading...")].compactMap { $0 }.joined(separator: " · "))"
            subtitle.text = String(localized: "Loading...")
            subtitle2.text = String(localized: "Loading...")
            invalidateIntrinsicContentSize()

            Task {
                let mediaModel = self.show.mediaModel
                guard let progress = await mediaModel.progress() else {
                    title.text = "\([show.status?.capitalized.localizedMediaMetadata].compactMap { $0 }.joined(separator: " · "))"
                    subtitle.text = String(localized: "Loading failed!")
                    subtitle2.text = String(localized: "Loading failed!")
                    invalidateIntrinsicContentSize()
                    return
                }

                let seasons = await self.fetchSeasons()

                var numberOfSeason = 0
                var episodesWatched = 0
                var episodesWatchedTime = 0
                var totalEpisodes = 0
                var totalEpisodesTime = 0
                var episodesToWatch = 0
                var episodesToWatchTime = 0

                for season in progress.seasons where season.number != 0 {
                    let theSeason = seasons?.first { $0.number == season.number }
                    numberOfSeason += 1
                    for episode in season.episodes {
                        let theEpisode = theSeason?.episodes?.first { $0.number == episode.number }
                        let theEpisodeRuntime = theEpisode?.runtime ?? self.show.runtime ?? 0
                        if episode.completed {
                            episodesWatched += 1
                            episodesWatchedTime += theEpisodeRuntime
                        } else {
                            episodesToWatch += 1
                            episodesToWatchTime += theEpisodeRuntime
                        }
                        totalEpisodes += 1
                        totalEpisodesTime += theEpisodeRuntime
                    }
                }

                let behind = progress.toRewatchCount > 0 ? 0 : progress.behind

                updateTitleWith(numberOfSeason: numberOfSeason,
                                hours: totalEpisodesTime / 60,
                                minutes: totalEpisodesTime % 60)

                updateSubtitleWith(episodesWatched: episodesWatched,
                                   totalEpisodes: totalEpisodes,
                                   hours: episodesWatchedTime / 60,
                                   minutes: episodesWatchedTime % 60)

                updateSubtitle2With(episodesToWatch: episodesToWatch,
                                    behind: behind,
                                    hours: episodesToWatchTime / 60,
                                    minutes: episodesToWatchTime % 60)

                // should use the cache now
                self.progress.media = mediaModel

                invalidateIntrinsicContentSize()
            }
        }
    }

    func updateTitleWith(numberOfSeason: Int, hours: Int, minutes: Int) {
        var text = [String?]()
        text.append(show.status?.capitalized.localizedMediaMetadata)

        var seasonInfo = ""
        if numberOfSeason <= 0 {
            // No season means we can just show the status and return
            title.text = show.status?.capitalized.localizedMediaMetadata
            return
        } else if numberOfSeason == 1 {
            seasonInfo += String(localized: "1 Season")
        } else {
            seasonInfo += String(format: NSLocalizedString("%@ Seasons", comment: ""), "\(numberOfSeason)")
        }

        if hours <= 0 {
            if minutes > 0 {
                seasonInfo += " (" + String(format: NSLocalizedString("%@m", comment: ""), String(minutes)) + ")"
            }
        } else {
            if minutes > 0 {
                seasonInfo += " (" + String(format: NSLocalizedString("%@h %@m", comment: ""), String(hours), String(minutes)) + ")"
            } else {
                seasonInfo += " (" + String(format: NSLocalizedString("%@h", comment: ""), String(hours)) + ")"
            }
        }
        text.append(seasonInfo)
        title.text = text.compactMap { $0 }.joined(separator: " · ")
    }

    func updateSubtitleWith(episodesWatched: Int, totalEpisodes: Int, hours: Int, minutes: Int) {
        if totalEpisodes == 0 {
            subtitle.text = String(localized: "No episode aired yet")
            return
        }
        var text = String(format: NSLocalizedString("%@ of %@ episodes watched", comment: ""), "\(episodesWatched)", "\(totalEpisodes)")
        if hours <= 0 {
            if minutes > 0 {
                text += " (" + String(format: NSLocalizedString("%@m", comment: ""), String(minutes)) + ")"
            }
        } else {
            if minutes > 0 {
                text += " (" + String(format: NSLocalizedString("%@h %@m", comment: ""), String(hours), String(minutes)) + ")"
            } else {
                text += " (" + String(format: NSLocalizedString("%@h", comment: ""), String(hours)) + ")"
            }
        }
        subtitle.text = text
    }

    func updateSubtitle2With(episodesToWatch: Int, behind: Int, hours: Int, minutes: Int) {
        if behind > 0, behind < episodesToWatch {
            subtitle2.text = String(format: NSLocalizedString("%@ episodes left to watch, %@ behind", comment: ""), "\(episodesToWatch)", "\(behind)")
            return
        }

        var text = ""
        if episodesToWatch == 0 {
            if show.status == "returning series" {
                subtitle2.text = String(localized: "You're up-to-date")
                return
            } else if show.status == "in production" {
                subtitle2.text = String(localized: "Not started yet")
                return
            } else if show.status == "planned" {
                subtitle2.text = String(localized: "Not started yet")
                return
            } else if show.status == "canceled" {
                subtitle2.text = String(localized: "You've watched all episodes")
                return
            } else if show.status == "ended" {
                subtitle2.text = String(localized: "You've watched all episodes")
                return
            } else {
                text += String(localized: "No episode")
            }
        } else if episodesToWatch == 1 {
            text = String(format: NSLocalizedString("%@ episode", comment: ""), "\(episodesToWatch)")
        } else {
            text = String(format: NSLocalizedString("%@ episodes", comment: ""), "\(episodesToWatch)")
        }

        if hours <= 0 {
            if minutes > 0 {
                text += " (" + String(format: NSLocalizedString("%@m", comment: ""), String(minutes)) + ")"
            }
        } else {
            if minutes > 0 {
                text += " (" + String(format: NSLocalizedString("%@h %@m", comment: ""), String(hours), String(minutes)) + ")"
            } else {
                text += " (" + String(format: NSLocalizedString("%@h", comment: ""), String(hours)) + ")"
            }
        }
        text = String(format: NSLocalizedString("%@ left to watch", comment: ""), text)
        subtitle2.text = text
    }

    func fetchSeasons() async -> [Season]? {
        guard let show = show else {
            return nil
        }

        guard let showId = show.identifiers.trakt else {
            return nil
        }

        do {
            let result: [Season] = try await withCheckedThrowingContinuation { continuation in
                TraktAPIProvider.provider.request(.seasons(id: showId), callbackQueue: DispatchQueue.global(qos: .userInitiated)) { result in
                    switch result {
                    case .success(let moyaResponse):
                        do {
                            let response = try moyaResponse.filterSuccessfulStatusCodes()

                            let seasons = try response.map([Season].self, using: TraktAPIProvider.decoder)

                            DispatchQueue.main.async {
                                self.seasons = seasons.filter { $0.number != 0 }
                            }

                            continuation.resume(returning: seasons)
                        } catch {
                            print("Seasons request JSON mapping failed! \(error)")
                            continuation.resume(throwing: error)
                        }
                    case .failure(let error):
                        print("Seasons request failure \(error)")
                        continuation.resume(throwing: error)
                    }
                }
            }
            return result
        } catch {
            return nil
        }
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        return seasons.count
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "season", for: indexPath) as! SeasonButtonCollectionViewCell

        cell.media = seasons[indexPath.item].mediaModel(given: show)

        return cell
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        delegate?.cell(self,
                       didSelect: seasons[indexPath.item])
    }
}

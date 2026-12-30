//
//  MediaCollectionViewCell.swift
//  Rippple
//
//  Created by Kevin Cador on 21/09/2019.
//  Copyright © Trakt. All rights reserved.
//

import Receiver
import UIKit

struct WatchedEpisodesWithPerson {
    let count: Int
    let lastWatchedAt: Date?
}

final class MediaCollectionViewCell: UICollectionViewCell {
    @IBOutlet var posterImageView: PosterImageView!
    @IBOutlet var mediaTitleLabel: UILabel!
    @IBOutlet var additionalInfoLabel: RedactableLabel!
    @IBOutlet private var captionStackView: UIStackView!

    /// Browse-sized poster with the title and info lines under it: 8 pt is the spacer plus the stack spacing.
    static var captionedSize: CGSize {
        CGSize(width: 100, height: 150 + 8 + captionHeight(for: .caption1) + captionHeight(for: .caption2))
    }

    /// A label rounds its height its own way, which can be taller than the font's rounded line height on Mac Catalyst.
    private static func captionHeight(for textStyle: UIFont.TextStyle) -> CGFloat {
        let label = UILabel()
        label.font = UIFont.preferredFont(forTextStyle: textStyle)
        label.text = " "
        return label.intrinsicContentSize.height
    }

    /// A 120 × 180 poster with 3 pt left under it, so the space to the card's edge matches the space below the
    /// last caption baseline in captioned rails.
    static let posterOnlySize = CGSize(width: 120, height: 183)

    var isRecentlyWatched = false
    var watchedEpisodes: WatchedEpisodesWithPerson?

    private let dateComponentsFormatter = DateComponentsFormatter()
    private let disposeBag = DisposeBag()
    private var isDisplayingActorEpisodeCount = false

    override func awakeFromNib() {
        super.awakeFromNib()

        posterImageView.layer.cornerRadius = ViewRadius.medium.rawValue
        posterImageView.layer.cornerCurve = .continuous
        posterImageView.layer.masksToBounds = true
        posterImageView.layer.borderWidth = 1
        posterImageView.layer.borderColor = UIColor.tertiarySystemFill.cgColor

        posterImageView.backgroundColor = UIColor.tertiarySystemFill

        var calendar = Calendar.current
        calendar.locale = Locale.ripppleDisplay
        dateComponentsFormatter.calendar = calendar
        dateComponentsFormatter.allowedUnits = [.second, .minute, .hour, .day, .month, .year]
        dateComponentsFormatter.maximumUnitCount = 1
        dateComponentsFormatter.unitsStyle = .short

        actorEpisodeCountsReceiver.listen { [weak self] redactsEpisodeCounts in
            guard let self = self else { return }
            guard self.isDisplayingActorEpisodeCount else { return }
            self.additionalInfoLabel.isRedactedByDefault = redactsEpisodeCounts
        }.disposed(by: disposeBag)
    }

    private let translations = MediaTranslations()

    private func displayTitle(for media: MediaModel) {
        translations.bind(media) { [weak self] in
            self?.mediaTitleLabel.text = self?.translations.title ?? media.movie?.title ?? media.show?.title
        }
        mediaTitleLabel.text = translations.title ?? media.movie?.title ?? media.show?.title
    }

    var cast: Cast? {
        didSet {
            clearAdditionalInfo()
            if let cast = cast {
                crew = nil
                mediaItem = nil

                captionStackView.isHidden = false
                additionalInfoLabel.isHidden = true
                mediaTitleLabel.isHidden = false

                if let movie = cast.movie {
                    displayTitle(for: .movie(movie))
                    posterImageView.movie = movie
                    if isRecentlyWatched, let lastWatchedDate = cast.recentlyWatchedAt {
                        additionalInfoLabel.isHidden = false
                        if lastWatchedDate > Date.now {
                            additionalInfoLabel.text = String(localized: "Just now...")
                        } else if lastWatchedDate.timeIntervalSince1970 == 0 {
                            additionalInfoLabel.text = String(localized: "Unknown")
                        } else {
                            additionalInfoLabel.text = String(format: NSLocalizedString("%@ ago", comment: ""), "\(dateComponentsFormatter.string(from: lastWatchedDate, to: Date.now) ?? "X")")
                        }
                    } else if let year = movie.releaseYear {
                        additionalInfoLabel.isHidden = false
                        additionalInfoLabel.text = "\(String(year))"
                    }
                } else if let show = cast.show {
                    posterImageView.show = show
                    if isRecentlyWatched, let watchedEpisodes = watchedEpisodes {
                        translations.bind(nil) {}
                        mediaTitleLabel.text = watchedEpisodes.count == 1 ? String(localized: "1 episode") : String(format: NSLocalizedString("%@ episodes", comment: ""), "\(watchedEpisodes.count)")
                    } else {
                        displayTitle(for: .show(show))
                    }
                    if isRecentlyWatched, let lastWatchedDate = watchedEpisodes?.lastWatchedAt ?? cast.recentlyWatchedAt {
                        additionalInfoLabel.isHidden = false
                        if lastWatchedDate > Date.now {
                            additionalInfoLabel.text = String(localized: "Just now...")
                        } else {
                            let ago = String(format: NSLocalizedString("%@ ago", comment: ""), "\(dateComponentsFormatter.string(from: lastWatchedDate, to: Date.now) ?? "X")")
                            additionalInfoLabel.text = watchedEpisodes?.count == 1 ? ago : "~\(ago)"
                        }
                    } else if let episodeCount = cast.episodeCount {
                        displayActorEpisodeCount(episodeCount)
                    }
                }
            }
        }
    }

    var crew: Job? {
        didSet {
            if let crew = crew {
                cast = nil
                mediaItem = nil
                clearAdditionalInfo()

                captionStackView.isHidden = false
                mediaTitleLabel.isHidden = false
                additionalInfoLabel.isHidden = false
                additionalInfoLabel.text = crew.jobs.joined(separator: ", ")

                if let movie = crew.movie {
                    displayTitle(for: .movie(movie))
                    posterImageView.movie = movie
//                    if let year = movie.releaseYear {
//                        additionalInfoLabel.isHidden = false
//                        additionalInfoLabel.text = "\(String(year))"
//                    }
                } else if let show = crew.show {
                    displayTitle(for: .show(show))
                    posterImageView.show = show
                }
            }
        }
    }

    var mediaItem: MediaItem? {
        didSet {
            if let mediaItem = mediaItem {
                cast = nil
                crew = nil
                clearAdditionalInfo()

                showPosterOnly()

                if let movie = mediaItem.movie {
                    posterImageView.movie = movie
                } else if let show = mediaItem.show {
                    posterImageView.show = show
                }
            }
        }
    }

    func showPosterOnly() {
        captionStackView.isHidden = true
    }

    private func clearAdditionalInfo() {
        isDisplayingActorEpisodeCount = false
        additionalInfoLabel.isRedactedByDefault = false
        additionalInfoLabel.text = nil
        additionalInfoLabel.isHidden = true
    }

    private func displayActorEpisodeCount(_ episodeCount: Int) {
        isDisplayingActorEpisodeCount = true
        additionalInfoLabel.isRedactedByDefault = UserDefaults.standard.bool(forKey: "GeneralSettings.actorEpisodeCountSpoilers")
        additionalInfoLabel.text = episodeCount <= 1 ? String(format: NSLocalizedString("%@ episode", comment: ""), "\(episodeCount)") : String(format: NSLocalizedString("%@ episodes", comment: ""), "\(episodeCount)")
        additionalInfoLabel.isHidden = false
    }
}

extension MediaCollectionViewCell: MediaDragSource {
    var dragMedia: MediaModel? {
        return mediaItem?.movie?.mediaModel ?? mediaItem?.show?.mediaModel
            ?? crew?.movie?.mediaModel ?? crew?.show?.mediaModel
            ?? cast?.movie?.mediaModel ?? cast?.show?.mediaModel
    }

    var dragPreviewView: UIView? {
        return posterImageView
    }
}

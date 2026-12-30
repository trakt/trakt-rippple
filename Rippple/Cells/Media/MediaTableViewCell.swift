//
//  MediaTableViewCell.swift
//  Rippple
//
//  Created by Kevin Cador on 12/11/2017.
//  Copyright © Trakt. All rights reserved.
//

import Receiver
import UIKit

protocol MediaTableViewCellDelegate: AnyObject {
    func cell(_ cell: MediaTableViewCell, action: MediaTableViewCell.Action)
}

final class MediaTableViewCell: TintedCanvasTableViewCell {
    enum Action {
        case details
        case close
    }

    weak var delegate: MediaTableViewCellDelegate? {
        didSet {
            cellContextMenu.controller = delegate as? UIViewController
            menuButtonContextMenu.controller = delegate as? UIViewController
        }
    }

    @IBOutlet var title: UILabel!
    @IBOutlet var subtitle: RedactableLabel!
    @IBOutlet var meta: CommentCountLabel?
    @IBOutlet var submeta: LinkEnabledLabel?
    @IBOutlet var episodeTitleLabel: RedactableLabel?

    @IBOutlet var progress: ShowProgressBar?

    @IBOutlet var poster: PosterButton!

    @IBOutlet var userFavoriteStatus: UserFavoritesImageView?
    @IBOutlet var watchlistedStatus: WatchlistImageView?
    @IBOutlet var watchedStatus: WatchedImageView?
    @IBOutlet var toWatchStatus: ToWatchImageView?
    @IBOutlet var collectedStatus: CollectedImageView?
    @IBOutlet var commentedStatus: CommentedImageView?
    @IBOutlet var ratedStatus: RatingImageView?
    @IBOutlet var hiddenStatus: HiddenImageView?
    @IBOutlet var droppedStatus: DroppedImageView?
    @IBOutlet var pinnedStatus: PinnedImageView?
    @IBOutlet var listedStatus: ListedImageView?

    @IBOutlet var whereToWatchImageView: WhereToWatchImageView?

    @IBOutlet var menuButtonContainter: UIView?
    @IBOutlet var closeButton: UIButton?

    @IBOutlet var notesButton: UIButton?

    @IBOutlet var rateButton: UIButton?

    private let disposeBag = DisposeBag()

    var ratedItem: RatedItem? {
        didSet {
            if let ratedItem = ratedItem {
                media = MediaModel(item: ratedItem)
            }
        }
    }

    var calendarMode = false
    var toWatchMode = false
    var dimmedIfWatched = true
    private let translations = MediaTranslations()

    var media: MediaModel! {
        didSet {
            translations.bind(media) { [weak self] in
                guard let self = self, let media = self.media else { return }
                self.title.text = self.translations.title ?? media.movie?.title ?? media.show?.title
                switch media {
                case .episode(let episode, _):
                    self.updateEpisodeSubtitle(for: episode, usesEventLabelFallback: self.calendarMode)
                case .season(let season, _):
                    self.updateSeasonSubtitle(for: season)
                case .showProgress(_, let progress):
                    if let episode = progress.nextEpisodeToWatch {
                        self.updateProgressTitle(for: episode)
                    }
                default:
                    break
                }
            }
            annotate(with: media)
            subtitle.isRedactedByDefault = false
            episodeTitleLabel?.isRedactedByDefault = false
            episodeTitleLabel?.text = nil
            episodeTitleLabel?.isHiddenInStackView = true

            switch media! {
            case .movie(let movie):
                cellContextMenu.media = media
                menuButtonContextMenu.media = media
                progress?.media = nil
                progress?.superview?.isHiddenInStackView = true
                whereToWatchImageView?.isHiddenInStackView = true
                setupMovie(movie: movie)
            case .show(let show):
                cellContextMenu.media = media
                menuButtonContextMenu.media = media
                progress?.hideIfNoProgress = true
                progress?.media = media
                whereToWatchImageView?.isHiddenInStackView = true
                setupShow(show: show)
            case .episode(let episode, let show):
                cellContextMenu.media = show.mediaModel
                menuButtonContextMenu.media = media
                progress?.media = nil
                progress?.superview?.isHiddenInStackView = true
                whereToWatchImageView?.isHiddenInStackView = true
                setupEpisode(episode: episode, show: show)
            case .season(let season, let show):
                cellContextMenu.media = show.mediaModel
                menuButtonContextMenu.media = media
                progress?.media = nil
                progress?.superview?.isHiddenInStackView = true
                whereToWatchImageView?.isHiddenInStackView = true
                setupSeason(season: season, show: show)
            case .list:
                fatalError()
            case .showProgress(let show, let showProgress):
                if let episode = showProgress.nextEpisodeToWatch {
                    cellContextMenu.media = show.mediaModel
                    menuButtonContextMenu.media = episode.mediaModel(given: show)
                } else {
                    cellContextMenu.media = show.mediaModel
                    menuButtonContextMenu.media = show.mediaModel
                }
                progress?.media = nil
                progress?.superview?.isHiddenInStackView = true
                whereToWatchImageView?.isHiddenInStackView = true // will be set after if needed
                setupShowProgress(episode: showProgress.nextEpisodeToWatch, show: show, progress: showProgress)
            }

            updateSyncWatchedDimmingIfNeeded()

            if rateButton?.isHidden == false {
                var configuration = rateButton?.configuration
                configuration?.indicator = .popup
                configuration?.baseBackgroundColor = UIColor { trait in
                    trait.userInterfaceStyle == .dark ? UIColor(asset: .globalTint).withAlphaComponent(0.2) : UIColor(asset: .globalTint).lighter(amount: 0.1).withAlphaComponent(0.2)
                }
                configuration?.title = ""
                configuration?.contentInsets = NSDirectionalEdgeInsets(top: 2,
                                                                       leading: 4,
                                                                       bottom: 2,
                                                                       trailing: 4)
                configuration?.imagePadding = .zero
                if let rating = media.userRating {
                    configuration?.image = UIImage(systemName: "\(rating).circle")
                } else {
                    configuration?.image = UIImage(systemName: "heart")
                }
                rateButton?.configuration = configuration

                rateButton?.menu = media.rateMenu
                rateButton?.showsMenuAsPrimaryAction = true
            }

            if let menuButtonContainter = menuButtonContainter {
                for subviews in menuButtonContainter.subviews {
                    subviews.removeFromSuperview()
                }

                let menuButton = UIButton(frame: menuButtonContainter.bounds)
                menuButton.translatesAutoresizingMaskIntoConstraints = false
                menuButtonContainter.addSubview(menuButton)
                NSLayoutConstraint.activate([
                    menuButton.topAnchor.constraint(equalTo: menuButtonContainter.topAnchor),
                    menuButton.bottomAnchor.constraint(equalTo: menuButtonContainter.bottomAnchor),
                    menuButton.leadingAnchor.constraint(equalTo: menuButtonContainter.leadingAnchor),
                    menuButton.trailingAnchor.constraint(equalTo: menuButtonContainter.trailingAnchor)
                ])

                menuButton.menu = menuButtonContextMenu.menu
                menuButton.showsMenuAsPrimaryAction = true
                menuButton.isPointerInteractionEnabled = true

                var configuration = UIButton.Configuration.plain()
                configuration.buttonSize = .large
                configuration.image = UIImage(systemName: "ellipsis")
                menuButton.configuration = configuration
                menuButton.preferredBehavioralStyle = .pad

                if media.showProgressShow != nil {
                    menuButton.addAction(UIAction { [weak self] _ in
                        guard let self = self else { return }
                        menuButton.menu = self.menuButtonContextMenu.toWatchMenu
                        UISelectionFeedbackGenerator().selectionChanged()
                        menuButton.imageView?.addSymbolEffect(.bounce.down.byLayer, options: .speed(1.3))
                    }, for: .menuActionTriggered)
                } else {
                    menuButton.addAction(UIAction { [weak self] _ in
                        guard let self = self else { return }
                        menuButton.menu = self.menuButtonContextMenu.menu
                        UISelectionFeedbackGenerator().selectionChanged()
                        menuButton.imageView?.addSymbolEffect(.bounce.down.byLayer, options: .speed(1.3))
                    }, for: .menuActionTriggered)
                }
            }
            invalidateIntrinsicContentSize()
        }
    }

    var note: String? {
        didSet {
            submeta?.isHiddenInStackView = false
            if let note = note, note.isEmpty == false {
                submeta?.attributedText = attributedString()
                notesButton?.isUserInteractionEnabled = true
            } else {
                submeta?.attributedText = nil
                submeta?.isHiddenInStackView = true
                notesButton?.isUserInteractionEnabled = false
            }
            invalidateIntrinsicContentSize()
        }
    }

    private var markdownParser = SpoilerMarkdownParser(font: UIFont.preferredFont(forTextStyle: .footnote, compatibleWith: UITraitCollection(preferredContentSizeCategory: min(UIApplication.shared.preferredContentSizeCategory, .extraExtraExtraLarge))),
                                                       automaticLinkDetectionEnabled: true)
    private func attributedString() -> NSAttributedString? {
        guard let note = note else { return nil }

        markdownParser.color = .label
        markdownParser.strike.strikeColor = .label
        markdownParser.strike.color = .label
        markdownParser.highlight.color = .label
        markdownParser.highlight.highlightColor = UIColor(asset: .globalTint).withAlphaComponent(0.4)
        markdownParser.spoiler.color = .label
        markdownParser.allSpoiler.color = .label
        markdownParser.displaySpoiler.color = .label
        markdownParser.mention.color = .label
        markdownParser.highlight.font = UIFont.preferredFont(forTextStyle: .footnote, compatibleWith: UITraitCollection(preferredContentSizeCategory: min(UIApplication.shared.preferredContentSizeCategory, .extraExtraExtraLarge)))

        markdownParser.spoilerStrategy = .showAllSpoilers

        return markdownParser.parse(note.htmlDecoded.emojiUnescapedString)
    }

    private let cellContextMenu = MediaContextMenuInteractionDelegate()
    private let menuButtonContextMenu = MediaContextMenuInteractionDelegate()

    override func awakeFromNib() {
        super.awakeFromNib()

        contentView.autoresizingMask = .flexibleHeight

        submeta?.isHiddenInStackView = true
        rateButton?.isHiddenInStackView = true

        rateButton?.backgroundColor = UIColor(asset: .globalTint).withAlphaComponent(0.1)

        poster.layer.cornerRadius = ViewRadius.medium.rawValue
        poster.layer.cornerCurve = .continuous
        poster.layer.masksToBounds = true
        poster.layer.borderWidth = 1
        poster.layer.borderColor = UIColor.tertiarySystemFill.cgColor

        poster.backgroundColor = UIColor.tertiarySystemFill

        let interaction = UIContextMenuInteraction(delegate: cellContextMenu)
        poster.addInteraction(interaction)

        onShowsHiddenFromProgressMediaChangedReceiver.hotOnly().listen { [weak self] _ in
            guard let self = self else { return }
            switch self.media {
            case .showProgress(let show, _):
                if show.isHiddenFromProgress {
                    self.contentView.alpha = 0.6
                } else {
                    self.contentView.alpha = 1.0
                }
            default:
                self.contentView.alpha = 1.0
            }
        }.disposed(by: disposeBag)

        onCommentsCountDisplayReceiver.listen { [weak self] _ in
            guard let self = self else { return }
            if case .showProgress = self.media { return }
            self.meta?.media = nil
            self.meta?.media = self.media
        }.disposed(by: disposeBag)

        meta?.maximumContentSizeCategory = .extraExtraExtraLarge
        userFavoriteStatus?.maximumContentSizeCategory = .extraExtraExtraLarge
        watchlistedStatus?.maximumContentSizeCategory = .extraExtraExtraLarge
        watchedStatus?.maximumContentSizeCategory = .extraExtraExtraLarge
        toWatchStatus?.maximumContentSizeCategory = .extraExtraExtraLarge
        collectedStatus?.maximumContentSizeCategory = .extraExtraExtraLarge
        commentedStatus?.maximumContentSizeCategory = .extraExtraExtraLarge
        ratedStatus?.maximumContentSizeCategory = .extraExtraExtraLarge
        hiddenStatus?.maximumContentSizeCategory = .extraExtraExtraLarge
        droppedStatus?.maximumContentSizeCategory = .extraExtraExtraLarge
        pinnedStatus?.maximumContentSizeCategory = .extraExtraExtraLarge
        rateButton?.maximumContentSizeCategory = .accessibilityExtraExtraLarge
        listedStatus?.maximumContentSizeCategory = .extraExtraExtraLarge

        onCompletedShowsChangedReceiver.hotOnly().listen { [weak self] _ in
            guard let self = self else { return }
            if dimmedIfWatched == false { return }
            if case .show(let show) = self.media {
                DispatchQueue.main.async {
                    if show.isCompleted, self.closeButton == nil {
                        self.contentView.alpha = 0.6
                    } else {
                        self.contentView.alpha = 1.0
                    }
                }
            }
        }.disposed(by: disposeBag)

        onSyncWatchedMoviesChangedReceiver.hotOnly().listen { [weak self] _ in
            guard let self = self else { return }
            if case .movie = self.media {
                self.updateSyncWatchedDimmingIfNeeded()
            }
        }.disposed(by: disposeBag)

        onSyncWatchedEpisodesChangedReceiver.hotOnly().listen { [weak self] _ in
            guard let self = self else { return }
            switch self.media {
            case .episode:
                self.updateSyncWatchedDimmingIfNeeded()
                self.updateEpisodeTitleRedactionIfNeeded()
            case .showProgress:
                self.updateEpisodeTitleRedactionIfNeeded()
            default:
                break
            }
        }.disposed(by: disposeBag)

        onShowsHiddenFromProgressMediaChangedReceiver.hotOnly().listen { [weak self] _ in
            guard let self = self else { return }
            if dimmedIfWatched == false { return }
            if case .showProgress(let show, _) = self.media {
                if show.isHiddenFromProgress, closeButton == nil {
                    contentView.alpha = 0.6
                } else {
                    contentView.alpha = 1.0
                }
            }
        }.disposed(by: disposeBag)

        onProgressCacheChangedReceiver.hotOnly().listen { [weak self] progress in
            guard let self = self else { return }
            if dimmedIfWatched == false { return }
            if case .season(let season, let show) = self.media, progress.show == show {
                DispatchQueue.main.async {
                    self.setDimmed(progress.showProgress.isWatched(season: season))
                }
            }
        }.disposed(by: disposeBag)

        RatingsManager.shared.onRatedItemsChangedReceiver.hotOnly().listen { [weak self] _ in
            guard let self = self else { return }
            guard let rateButton = self.rateButton else { return }
            if rateButton.isHidden == false {
                var configuration = rateButton.configuration
                if let rating = self.media.userRating {
                    configuration?.image = UIImage(systemName: "\(rating).circle")
                } else {
                    configuration?.image = UIImage(systemName: "heart")
                }
                rateButton.configuration = configuration

                rateButton.menu = self.media.rateMenu
            }
        }.disposed(by: disposeBag)

        notesButton?.isUserInteractionEnabled = false
    }

    private func setDimmed(_ dimmed: Bool) {
        if dimmedIfWatched == false || closeButton != nil {
            contentView.alpha = 1.0
        } else {
            contentView.alpha = dimmed ? 0.6 : 1.0
        }
    }

    private func updateSyncWatchedDimmingIfNeeded() {
        switch media {
        case .movie(let movie):
            setDimmed(SyncWatchedManager.shared.isWatched(type: .movies,
                                                          traktId: movie.identifiers.trakt!))
        case .episode(let episode, _):
            setDimmed(SyncWatchedManager.shared.isWatched(type: .episodes,
                                                          traktId: episode.identifiers.trakt!))
        default:
            break
        }
    }

    private func episodeEventLabel(for episode: Episode) -> String? {
        switch episode.episodeType {
        case .seriesPremiere?:
            return String(localized: "Series Premiere")
        case .seasonPremiere?:
            return String(localized: "Season Premiere")
        case .midSeasonFinale?:
            return String(localized: "Mid Season Finale")
        case .midSeasonPremiere?:
            return String(localized: "Mid Season Premiere")
        case .seasonFinale?:
            return String(localized: "Season Finale")
        case .seriesFinale?:
            return String(localized: "Series Finale")
        case .standard?, .unknown?, nil:
            if episode.season == 1, episode.number == 1 {
                return String(localized: "Series Premiere")
            } else if episode.number == 1 {
                return String(localized: "Season Premiere")
            } else {
                return nil
            }
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()

        notesButton?.isUserInteractionEnabled = false

        submeta?.isHiddenInStackView = true
        subtitle.isRedactedByDefault = false
        episodeTitleLabel?.isRedactedByDefault = false
        episodeTitleLabel?.text = nil
        episodeTitleLabel?.isHiddenInStackView = true
        dimmedIfWatched = true
        menuButtonContainter?.isHiddenInStackView = false
    }

    /// The notes button covers the note, so taps on its links are routed to the label instead.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hitView = super.hitTest(point, with: event)
        guard hitView != nil,
              let submeta = submeta,
              submeta.isHidden == false,
              submeta.containsURL(at: convert(point, to: submeta)) else { return hitView }
        return submeta
    }

    private func setupMovie(movie: Movie) {
        title.text = translations.title ?? movie.title

        if calendarMode == true {
            var info = [String]()
            if let release = movie.releaseYear {
                info.append("\(release)")
            }
            if let status = movie.status, status != "released" {
                info.append(status.localizedMediaMetadata)
            }
            subtitle.text = info.joined(separator: " · ")
            submeta?.isHiddenInStackView = false

            let media: MediaModel = .movie(movie)

            userFavoriteStatus?.media = media
            collectedStatus?.media = media
            watchlistedStatus?.media = media
            watchedStatus?.media = media
            toWatchStatus?.isHiddenInStackView = true
            commentedStatus?.media = media
            if let ratedItem = ratedItem {
                ratedStatus?.ratedItem = ratedItem
            } else {
                ratedStatus?.media = media
            }
            hiddenStatus?.isHiddenInStackView = true
            pinnedStatus?.isHiddenInStackView = true
            droppedStatus?.isHiddenInStackView = true
            listedStatus?.isHiddenInStackView = true

            poster.movie = movie

            whereToWatchImageView?.media = media

            return
        }

        var info = [String]()
        if let release = movie.releaseYear {
            info.append("\(release)")
        }
        if let status = movie.status, status != "released" {
            info.append(status.localizedMediaMetadata)
        }
        subtitle.text = info.joined(separator: " · ")

        let media: MediaModel = .movie(movie)
        meta?.media = media

        if toWatchMode {
            userFavoriteStatus?.isHiddenInStackView = true
            collectedStatus?.media = media
            watchlistedStatus?.isHiddenInStackView = true
            watchedStatus?.isHiddenInStackView = true
            toWatchStatus?.isHiddenInStackView = true
            commentedStatus?.isHiddenInStackView = true
            ratedStatus?.isHiddenInStackView = true
            hiddenStatus?.isHiddenInStackView = true
            droppedStatus?.isHiddenInStackView = true
            pinnedStatus?.isHiddenInStackView = true
            whereToWatchImageView?.media = media
            listedStatus?.isHiddenInStackView = true
        } else {
            userFavoriteStatus?.media = media
            collectedStatus?.media = media
            watchlistedStatus?.media = media
            watchedStatus?.media = media
            toWatchStatus?.isHiddenInStackView = true
            commentedStatus?.media = media
            if let ratedItem = ratedItem {
                ratedStatus?.ratedItem = ratedItem
            } else {
                ratedStatus?.media = media
            }
            hiddenStatus?.isHiddenInStackView = true
            droppedStatus?.isHiddenInStackView = true
            pinnedStatus?.media = media
            whereToWatchImageView?.media = media
            listedStatus?.media = media
        }

        poster.movie = movie
    }

    private func setupEpisode(episode: Episode, show: Show) {
        title.text = translations.title ?? show.title

        if calendarMode == true {
            let media: MediaModel = .episode(episode, show)
            watchlistedStatus?.media = media
            watchedStatus?.media = media
            userFavoriteStatus?.isHiddenInStackView = true
            collectedStatus?.media = media
            toWatchStatus?.isHiddenInStackView = true
            commentedStatus?.media = media

            updateEpisodeSubtitle(for: episode, usesEventLabelFallback: true)

            submeta?.isHiddenInStackView = false

            if let ratedItem = ratedItem {
                ratedStatus?.ratedItem = ratedItem
            } else {
                ratedStatus?.media = media
            }
            hiddenStatus?.isHiddenInStackView = true
            pinnedStatus?.isHiddenInStackView = true
            droppedStatus?.isHiddenInStackView = true
            listedStatus?.isHiddenInStackView = true

            poster.show = show

            whereToWatchImageView?.media = media

            return
        }

        updateEpisodeSubtitle(for: episode)

        let media: MediaModel = .episode(episode, show)
        meta?.media = media

        watchlistedStatus?.media = media
        watchedStatus?.media = media
        userFavoriteStatus?.isHiddenInStackView = true
        collectedStatus?.media = media
        toWatchStatus?.isHiddenInStackView = true
        commentedStatus?.media = media
        if let ratedItem = ratedItem {
            ratedStatus?.ratedItem = ratedItem
        } else {
            ratedStatus?.media = media
        }
        hiddenStatus?.isHiddenInStackView = true
        pinnedStatus?.isHiddenInStackView = true
        droppedStatus?.isHiddenInStackView = true
        whereToWatchImageView?.media = media
        listedStatus?.media = media

        poster.show = show
    }

    private func updateProgressTitle(for episode: Episode) {
        if let episodeTitle = translations.episodeTitle ?? episode.title {
            episodeTitleLabel?.isRedactedByDefault =
                episode.isWatched == false &&
                UserDefaults.standard.bool(forKey: "GeneralSettings.towatchepisodetitle") == false
            episodeTitleLabel?.text = episodeTitle
            episodeTitleLabel?.isHiddenInStackView = false
        } else {
            episodeTitleLabel?.text = nil
            episodeTitleLabel?.isHiddenInStackView = true
        }
    }

    private func setupShowProgress(episode: Episode?, show: Show, progress: ShowProgress) {
        if let episode = episode {
            title.text = translations.title ?? show.title

            var subtitleText = episode.localizedEpisodeNumber
            if let runtime = episode.runtime {
                subtitleText = "\(subtitleText) · \(runtime)′"
            } else if let runtime = show.runtime {
                subtitleText = "\(subtitleText) · \(runtime)′"
            }
            if let episodeType = episode.episodeType {
                switch episodeType {
                case .standard:
                    break
                case .seriesPremiere:
                    subtitleText = String(format: NSLocalizedString("%@ · Series Premiere", comment: ""), "\(subtitleText)")
                case .seasonPremiere:
                    subtitleText = String(format: NSLocalizedString("%@ · Season Premiere", comment: ""), "\(subtitleText)")
                case .midSeasonFinale:
                    subtitleText = String(format: NSLocalizedString("%@ · Mid Season Finale", comment: ""), "\(subtitleText)")
                case .midSeasonPremiere:
                    subtitleText = String(format: NSLocalizedString("%@ · Mid Season Premiere", comment: ""), "\(subtitleText)")
                case .seasonFinale:
                    subtitleText = String(format: NSLocalizedString("%@ · Season Finale", comment: ""), "\(subtitleText)")
                case .seriesFinale:
                    subtitleText = String(format: NSLocalizedString("%@ · Series Finale", comment: ""), "\(subtitleText)")
                case .unknown:
                    break
                }
            }
            subtitle.setText(subtitleText, flaggingFinaleOf: episode, redacting: nil)

            submeta?.isHiddenInStackView = true
            updateProgressTitle(for: episode)

            if progress.toRewatchCount > 0 {
                meta?.text = String(format: NSLocalizedString("%@ to rewatch", comment: ""), "\(progress.toRewatchCount)")
            } else if progress.isNeverStartedSummary {
                meta?.text = String(format: NSLocalizedString("%@ aired", comment: ""), "\(progress.aired)")
            } else {
                let behind = progress.behind
                let leftToWatch = progress.leftToWatch
                if behind > 0, leftToWatch > behind {
                    meta?.text = String(format: NSLocalizedString("%@ behind, %@ left", comment: ""), "\(behind)", "\(leftToWatch)")
                } else if behind > 0 {
                    meta?.text = String(format: NSLocalizedString("%@ behind", comment: ""), "\(behind)")
                } else {
                    meta?.text = String(localized: "At least one behind")
                }
            }

            userFavoriteStatus?.isHiddenInStackView = true
            collectedStatus?.media = .episode(episode, show)
            watchlistedStatus?.isHiddenInStackView = true
            watchedStatus?.isHiddenInStackView = true
            toWatchStatus?.isHiddenInStackView = true
            commentedStatus?.isHiddenInStackView = true
            ratedStatus?.isHiddenInStackView = true
            hiddenStatus?.isHiddenInStackView = true
            pinnedStatus?.isHiddenInStackView = true
            droppedStatus?.isHiddenInStackView = true
            whereToWatchImageView?.media = media
            listedStatus?.isHiddenInStackView = true

            poster.show = show
        }

        if dimmedIfWatched == false {
            contentView.alpha = 1.0
        } else {
            if show.isHiddenFromProgress, closeButton == nil {
                contentView.alpha = 0.6
            } else {
                contentView.alpha = 1.0
            }
        }
    }

    private func updateEpisodeSubtitle(for episode: Episode,
                                       usesEventLabelFallback: Bool = false) {
        if let episodeTitle = translations.episodeTitle ?? episode.title {
            let episodeText = episode.localizedEpisodeNumber + " · \(episodeTitle)"
            let episodeTitleRange = (episodeText as NSString).range(of: episodeTitle,
                                                                    options: .backwards)
            subtitle.isRedactedByDefault =
                episode.isWatched == false &&
                UserDefaults.standard.bool(forKey: "GeneralSettings.listsepisodetitle") == false
            subtitle.setText(episodeText, flaggingFinaleOf: episode, redacting: episodeTitleRange)
        } else if usesEventLabelFallback,
                  let eventLabel = episodeEventLabel(for: episode) {
            subtitle.isRedactedByDefault = false
            subtitle.setText(episode.localizedEpisodeNumber + " · \(eventLabel)", flaggingFinaleOf: episode, redacting: nil)
        } else {
            subtitle.isRedactedByDefault = false
            subtitle.setText(episode.localizedEpisodeNumber, flaggingFinaleOf: episode, redacting: nil)
        }
    }

    private func updateEpisodeTitleRedactionIfNeeded() {
        let label: RedactableLabel
        let episode: Episode
        let alwaysShowsSetting: String

        switch media {
        case .episode(let currentEpisode, _):
            label = subtitle
            episode = currentEpisode
            alwaysShowsSetting = "GeneralSettings.listsepisodetitle"
        case .showProgress(_, let progress):
            guard let episodeTitleLabel = episodeTitleLabel,
                  let nextEpisodeToWatch = progress.nextEpisodeToWatch else { return }
            label = episodeTitleLabel
            episode = nextEpisodeToWatch
            alwaysShowsSetting = "GeneralSettings.towatchepisodetitle"
        default:
            return
        }

        let isRedactedByDefault =
            episode.isWatched == false &&
            UserDefaults.standard.bool(forKey: alwaysShowsSetting) == false
        if label.isRedactedByDefault != isRedactedByDefault {
            label.isRedactedByDefault = isRedactedByDefault
        }
    }

    private func updateSeasonSubtitle(for season: Season) {
        if let seasonTitle = translations.seasonTitle ?? season.title {
            subtitle.text = seasonTitle
        } else if season.number > 0 {
            subtitle.text = String(format: NSLocalizedString("Season %@", comment: ""), "\(season.number)")
        } else {
            subtitle.text = String(localized: "A Season")
        }
    }

    private func setupSeason(season: Season, show: Show) {
        title.text = translations.title ?? show.title
        updateSeasonSubtitle(for: season)

        meta?.media = media

        userFavoriteStatus?.isHiddenInStackView = true
        collectedStatus?.isHiddenInStackView = true
        watchlistedStatus?.media = media
        watchedStatus?.media = media
        toWatchStatus?.isHiddenInStackView = true
        commentedStatus?.isHiddenInStackView = true
        if let ratedItem = ratedItem {
            ratedStatus?.ratedItem = ratedItem
        } else {
            ratedStatus?.media = media
        }
        hiddenStatus?.media = media
        pinnedStatus?.isHiddenInStackView = true
        droppedStatus?.isHiddenInStackView = true
        whereToWatchImageView?.media = media
        listedStatus?.media = media

        poster.season = (show, season)

        setDimmed(false)
        guard show.isWatchedAtLeastOnce else { return }

        show.mediaModel.progress { [weak self] progress in
            DispatchQueue.main.async {
                guard let self = self else { return }
                guard case .season(let currentSeason, let currentShow) = self.media,
                      currentSeason == season,
                      currentShow == show else { return }

                self.setDimmed(progress?.isWatched(season: season) == true)
            }
        }
    }

    private func setupShow(show: Show) {
        title.text = translations.title ?? show.title

        var info = [String]()
        if let airedEpisodes = show.airedEpisodes, airedEpisodes != 0 {
            info.append(String(format: NSLocalizedString("%@ episode%@", comment: ""), "\(airedEpisodes)", "\(airedEpisodes > 1 ? "s" : "")"))
        } else if let release = show.releaseYear {
            info.append("\(release)")
        }
        if let status = show.status, status != "returning series" {
            info.append(status.capitalized.localizedMediaMetadata)
        }
        subtitle.text = info.joined(separator: " · ")

        meta?.media = media

        userFavoriteStatus?.media = media
        watchlistedStatus?.media = media
        watchedStatus?.media = media
        toWatchStatus?.media = media
        collectedStatus?.media = media
        commentedStatus?.isHiddenInStackView = true
        if let ratedItem = ratedItem {
            ratedStatus?.ratedItem = ratedItem
        } else {
            ratedStatus?.media = media
        }
        hiddenStatus?.media = media
        droppedStatus?.media = media
        pinnedStatus?.media = media
        whereToWatchImageView?.media = media
        listedStatus?.media = media

        poster.show = show

        if dimmedIfWatched == false {
            contentView.alpha = 1.0
        } else {
            if show.isCompleted, closeButton == nil {
                contentView.alpha = 0.6
            } else {
                contentView.alpha = 1.0
            }
        }
    }

    @IBAction func posterAction(_ sender: Any) {
        guard let delegate = delegate else { return }
        delegate.cell(self, action: .details)
    }

    @IBAction func closeAction(_ sender: Any) {
        guard let delegate = delegate else { return }
        delegate.cell(self, action: .close)
    }
}

extension MediaTableViewCell: MediaDragSource {
    var dragMedia: MediaModel? {
        return media
    }

    var dragPreviewView: UIView? {
        return poster.imageView
    }
}

//
//  MediaTitleCardView.swift
//  Rippple
//
//  Created by Kevin Cador on 14/01/2019.
//  Copyright © Trakt. All rights reserved.
//

import Haring
import Moya
import Receiver
import UIKit

extension UIFont {
    func withTraits(traits: UIFontDescriptor.SymbolicTraits) -> UIFont {
        let descriptor = fontDescriptor.withSymbolicTraits(traits)
        return UIFont(descriptor: descriptor!, size: 0) // size 0 means keep the size as it is
    }

    func bold() -> UIFont {
        return withTraits(traits: .traitBold)
    }

    func italic() -> UIFont {
        return withTraits(traits: .traitItalic)
    }
}

protocol MediaTitleCardViewDelegate: AnyObject {
    func titleCardView(_ view: MediaTitleCardView, action: MediaTitleCardView.Action)
}

extension UIView {
    var isHiddenInStackView: Bool {
        get {
            return isHidden
        }
        set {
            if isHidden != newValue {
                isHidden = newValue
            }
        }
    }
}

final class MediaTitleCardView: UIView {
    private let disposeBag = DisposeBag()

    enum Action {
        case presentShow
        case presentCertifications
        case presentMedia(MediaModel)
        case presentReactions
    }

    weak var delegate: MediaTitleCardViewDelegate?

    @IBOutlet var genreLabel: RedactableLabel!
    @IBOutlet var certificationLabel: UILabel!

    @IBOutlet var certificationBorderView: UIView!
    @IBOutlet private var certificationButton: UIButton!

    private let parentalGuideIndicators = ParentalGuideIndicatorsView()
    private let reactionsView = CommunityReactionsView(frame: .zero)
    private var parentalGuideRequest: Cancellable?
    private var parentalGuideRequestID = UUID()

    @IBOutlet var ratingsStack: UIView!
    @IBOutlet var rottenTomatoesCriticsRating: EFCountingLabel!
    @IBOutlet var rottenTomatoesAudienceRating: EFCountingLabel!
    @IBOutlet var rottentTomatoesCriticsImage: UIImageView!
    @IBOutlet var rottenTomatoesAudienceImage: UIImageView!

    @IBOutlet var runtimeLabel: UILabel!
    @IBOutlet var stingerLabel: UILabel!

    @IBOutlet var mainActionButton: UIButton!
    @IBOutlet var secondaryActionButton: UIButton!

    private var mainActionButtonMinHeightConstraint: NSLayoutConstraint?
    private var secondaryActionButtonMinHeightConstraint: NSLayoutConstraint?

    @IBOutlet var cardView: UIView!

    private var cancellable: Cancellable? {
        willSet {
            cancelCancellable()
        }
    }

    deinit {
        parentalGuideRequest?.cancel()
        cancelCancellable()
    }

    private var debouncedUpdateQuickActions: Debouncer!

    static func loadFromNib() -> MediaTitleCardView {
        guard let view = UINib(nibName: "MediaTitleCardView", bundle: nil).instantiate(withOwner: nil).first as? MediaTitleCardView else {
            fatalError("MediaTitleCardView.xib must contain a MediaTitleCardView")
        }
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }

    override func awakeFromNib() {
        super.awakeFromNib()

        backgroundColor = .clear
        maximumContentSizeCategory = .extraExtraLarge
        // The ratings row's icons have a fixed size, so its text can't grow past the default either.
        ratingsStack.maximumContentSizeCategory = .large
        // Fonts follow the card's capped size instead of the app's.
        for label in [runtimeLabel, stingerLabel, genreLabel, rottenTomatoesCriticsRating, rottenTomatoesAudienceRating] as [UILabel] {
            label.adjustsFontForContentSizeCategory = true
        }

        rottenTomatoesCriticsRating.method = .easeInOut
        rottenTomatoesCriticsRating.formatBlock = { value in
            String(format: "%02d", Int(value)) + "%"
        }
        rottenTomatoesCriticsRating.font = .preferredMonospacedFont(for: .caption2, weight: .regular)
        rottenTomatoesAudienceRating.method = .easeInOut
        rottenTomatoesAudienceRating.formatBlock = { value in
            String(format: "%02d", Int(value)) + "%"
        }
        rottenTomatoesAudienceRating.font = .preferredMonospacedFont(for: .caption2, weight: .regular)

        debouncedUpdateQuickActions = Debouncer(delay: 0.5) { [weak self] in
            guard let self = self else { return }
            UIView.performWithoutAnimation {
                self.mainActionButton.imageView?.removeAllSymbolEffects(animated: false)
                self.secondaryActionButton.imageView?.removeAllSymbolEffects(animated: false)
                self.updateQuickActions()
                self.mainActionButton.updateConfiguration()
                self.secondaryActionButton.updateConfiguration()
                self.layoutIfNeeded()
            }
        }

        registerForTraitChanges([UITraitUserInterfaceStyle.self],
                                action: #selector(configureView))
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self],
                                action: #selector(contentSizeCategoryDidChange))

        if let stack = certificationLabel.superview as? UIStackView {
            stack.insertArrangedSubview(parentalGuideIndicators, at: 2)
            stack.alignment = .center
            stack.isLayoutMarginsRelativeArrangement = true
            stack.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 0, leading: 3, bottom: 0, trailing: 3)
        }
        certificationLabel.adjustsFontForContentSizeCategory = true
        certificationLabel.textColor = .label
        certificationButton.accessibilityLabel = String(localized: "Certifications and parental guide")
        certificationButton.accessibilityHint = String(localized: "Show age ratings and content guidance")
        certificationLabel.isAccessibilityElement = false

        certificationBorderView.layer.borderWidth = 0.8
        certificationBorderView.layer.borderColor = UIColor.secondaryLabel.cgColor
        certificationBorderView.layer.cornerRadius = 5.0
        certificationBorderView.layer.cornerCurve = .continuous

        // Community reactions sit on the card's trailing edge, vertically centered on the runtime. They live outside
        // the baseline-aligned runtime row, which ends just before them so the stinger label never runs underneath.
        if let runtimeStack = runtimeLabel.superview as? UIStackView,
           let cardContentStack = runtimeStack.superview?.superview,
           let cardContentView = cardContentStack.superview {
            reactionsView.translatesAutoresizingMaskIntoConstraints = false
            cardContentView.addSubview(reactionsView)
            stingerLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
            stingerLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            NSLayoutConstraint.activate([
                reactionsView.trailingAnchor.constraint(equalTo: cardContentStack.trailingAnchor),
                reactionsView.centerYAnchor.constraint(equalTo: runtimeLabel.centerYAnchor),
                runtimeStack.trailingAnchor.constraint(equalTo: reactionsView.leadingAnchor, constant: -8)
            ])
        }
        reactionsView.addAction(UIAction { [weak self] _ in
            guard let self = self else { return }
            self.delegate?.titleCardView(self, action: .presentReactions)
        }, for: .touchUpInside)

        onShowsToWatchChangedReceiver.hotOnly().listen { [weak self] _ in
            guard let self = self else { return }
            guard let media = self.media else { return }
            // If it's a show, we update quick actions
            if media.showShow != nil {
                DispatchQueue.main.async {
                    self.debouncedUpdateQuickActions.call()
                }
            }
        }.disposed(by: disposeBag)

        onSyncWatchedShowsChangedReceiver.hotOnly().listen { [weak self] _ in
            guard let self = self else { return }
            self.debouncedUpdateQuickActions.call()
        }.disposed(by: disposeBag)

        onSyncWatchedMoviesChangedReceiver.hotOnly().listen { [weak self] _ in
            guard let self = self else { return }
            self.debouncedUpdateQuickActions.call()
        }.disposed(by: disposeBag)

        onSyncWatchedEpisodesChangedReceiver.hotOnly().listen { [weak self] _ in
            guard let self = self else { return }
            guard case .episode = self.media else { return }
            self.updateEpisodeMetadataRedactionIfNeeded()
            self.debouncedUpdateQuickActions.call()
        }.disposed(by: disposeBag)

        RatingsManager.shared.onRatedItemsChangedReceiver.hotOnly().listen { [weak self] _ in
            guard let self = self else { return }
            self.debouncedUpdateQuickActions.call()
        }.disposed(by: disposeBag)

        WatchingManager.shared.onWatchingItemChangedReceiver.hotOnly().listen { [weak self] _ in
            guard let self = self else { return }
            self.debouncedUpdateQuickActions.call()
        }.disposed(by: disposeBag)

        onProgressCacheChangedReceiver.listen { [weak self] progress in
            guard let self = self else { return }
            guard case .show(let show) = self.media else { return }
            if progress.show == show {
                self.debouncedUpdateQuickActions.call()
            }
        }.disposed(by: disposeBag)

        mainActionButton.configuration = UIButton.Configuration.borderedTinted()
        mainActionButton.configuration?.imagePadding = 5
        secondaryActionButton.configuration = UIButton.Configuration.borderedTinted()
        secondaryActionButton.configuration?.imagePadding = 5

        let actionButtonsMinimumHeight = quickActionButtonMinimumHeight()
        let mainActionButtonMinHeightConstraint = mainActionButton.heightAnchor.constraint(
            greaterThanOrEqualToConstant: actionButtonsMinimumHeight
        )
        mainActionButtonMinHeightConstraint.priority = .required
        mainActionButtonMinHeightConstraint.isActive = true
        self.mainActionButtonMinHeightConstraint = mainActionButtonMinHeightConstraint

        let secondaryActionButtonMinHeightConstraint = secondaryActionButton.heightAnchor.constraint(
            greaterThanOrEqualToConstant: actionButtonsMinimumHeight
        )
        secondaryActionButtonMinHeightConstraint.priority = .required
        secondaryActionButtonMinHeightConstraint.isActive = true
        self.secondaryActionButtonMinHeightConstraint = secondaryActionButtonMinHeightConstraint

        applyQuickActionButtonMultilineTitleStyle(mainActionButton)
        applyQuickActionButtonMultilineTitleStyle(secondaryActionButton)
    }

    /// The season and episode lines are attributed text, so their fonts are rebuilt for the new size.
    @objc
    private func contentSizeCategoryDidChange() {
        updateQuickActionButtonMinimumHeightsForTraitChanges()
        switch media {
        case .episode:
            updateEpisodeMetadata()
        case .season:
            updateSeasonMetadata()
        default:
            break
        }
    }

    private func updateQuickActionButtonMinimumHeightsForTraitChanges() {
        let actionButtonsMinimumHeight = quickActionButtonMinimumHeight()
        mainActionButtonMinHeightConstraint?.constant = actionButtonsMinimumHeight
        secondaryActionButtonMinHeightConstraint?.constant = actionButtonsMinimumHeight
    }

    private func quickActionButtonMinimumHeight() -> CGFloat {
        let font = UIFont.preferredFont(forTextStyle: .callout, compatibleWith: traitCollection)
        let twoLineTextHeight = font.lineHeight * 2
        var configuration = UIButton.Configuration.borderedTinted()
        configuration.imagePadding = 5
        let verticalInsets = configuration.contentInsets.top + configuration.contentInsets.bottom
        let titleSubtitleSpacing: CGFloat = 2
        return ceil(twoLineTextHeight + titleSubtitleSpacing + verticalInsets)
    }

    private func applyQuickActionButtonMultilineTitleStyle(_ button: UIButton) {
        guard var config = button.configuration else { return }
        config.titleLineBreakMode = .byWordWrapping
        config.subtitleLineBreakMode = .byWordWrapping
        button.configuration = config
    }

    @objc
    private func configureView() {
        certificationBorderView.layer.borderColor = UIColor.secondaryLabel.cgColor
    }

    private let contextMenuHelper = ContextMenuHelper()

    private let translations = MediaTranslations()

    var media: MediaModel? {
        didSet {
            translations.bind(media) { [weak self] in
                self?.updateEpisodeMetadata()
                self?.updateSeasonMetadata()
            }
            if oldValue == media { return }
            guard let media = media else { return }
            genreLabel.isRedactedByDefault = false
            switch media {
            case .movie(let movie):
                if let genres = movie.genres {
                    genreLabel.text = genres.map(\.localizedMediaMetadata).joined(separator: ", ").capitalized
                } else {
                    genreLabel.text = ""
                }
                genreLabel.isHiddenInStackView = genreLabel.text!.isEmpty == true

                if let certification = movie.certification {
                    certificationLabel.text = certification
                } else {
                    certificationLabel.text = ""
                }
                certificationLabel.superview?.isHiddenInStackView = certificationLabel.text!.isEmpty == true
                certificationBorderView.isHiddenInStackView = certificationLabel.text!.isEmpty == true

                if let tmdbId = movie.identifiers.tmdb {
                    stingerLabel.text = String(localized: "Loading stinger info...")
                    stingerLabel.alpha = 0.0
                    cancellable = fetchStingerFor(service: TmdbAPIService.movieKeywords(tmdbId))
                } else {
                    stingerLabel.text = String(localized: "No stinger")
                    stingerLabel.alpha = 0.0
                }

                fetchRatingsFor(type: .movie(movieId: movie.identifiers.trakt!))
            case .show(let show):
                if let genres = show.genres {
                    genreLabel.text = genres.map(\.localizedMediaMetadata).joined(separator: ", ").capitalized
                } else {
                    genreLabel.text = ""
                }
                genreLabel.isHiddenInStackView = genreLabel.text!.isEmpty == true

                if let certification = show.certification {
                    certificationLabel.text = certification
                } else {
                    certificationLabel.text = ""
                }
                certificationLabel.superview?.isHiddenInStackView = certificationLabel.text!.isEmpty == true
                certificationBorderView.isHiddenInStackView = certificationLabel.text!.isEmpty == true

                stingerLabel.text = String(localized: "No stinger")
                stingerLabel.alpha = 0.0

                fetchRatingsFor(type: .show(showId: show.identifiers.trakt!))
            case .episode(let episode, _):
                updateEpisodeMetadata()

                certificationLabel.superview?.isHiddenInStackView = true
                certificationBorderView.isHiddenInStackView = true
                ratingsStack.isHiddenInStackView = true

                if let episodeType = episode.episodeType {
                    switch episodeType {
                    case .standard:
                        stingerLabel.text = ""
                        stingerLabel.alpha = 0.0
                    case .seriesPremiere:
                        stingerLabel.text = String(localized: "Series Premiere")
                        stingerLabel.alpha = 1.0
                    case .seasonPremiere:
                        stingerLabel.text = String(localized: "Season Premiere")
                        stingerLabel.alpha = 1.0
                    case .midSeasonFinale:
                        stingerLabel.text = String(localized: "Mid Season Finale")
                        stingerLabel.alpha = 1.0
                    case .midSeasonPremiere:
                        stingerLabel.text = String(localized: "Mid Season Premiere")
                        stingerLabel.alpha = 1.0
                    case .seasonFinale:
                        stingerLabel.text = String(localized: "Season Finale")
                        stingerLabel.alpha = 1.0
                    case .seriesFinale:
                        stingerLabel.text = String(localized: "Series Finale")
                        stingerLabel.alpha = 1.0
                    case .unknown:
                        break
                    }
                    stingerLabel.alpha = 1.0
                } else {
                    stingerLabel.text = ""
                    stingerLabel.alpha = 0.0
                }
            case .season:
                updateSeasonMetadata()

                certificationLabel.isHiddenInStackView = true
                certificationBorderView.isHiddenInStackView = true
                ratingsStack.isHiddenInStackView = true

                stingerLabel.text = ""
                stingerLabel.alpha = 0.0
            case .list:
                fatalError()
            case .showProgress:
                fatalError()
            }
            reactionsView.media = media
            updateParentalGuide()
            debouncedUpdateQuickActions.fireNow()

            updateRuntimeDisplay()
        }
    }

    func prepareForReuse() {
        parentalGuideRequest?.cancel()
        parentalGuideRequestID = UUID()
        parentalGuideIndicators.configure(guide: nil)
        reactionsView.media = nil
        media = nil
    }

    private func updateParentalGuide() {
        parentalGuideRequest?.cancel()
        parentalGuideRequestID = UUID()
        let requestID = parentalGuideRequestID
        let target = MediaInfoTarget(media: media)
        parentalGuideIndicators.configure(guide: nil)
        parentalGuideIndicators.isHiddenInStackView = target == nil
        certificationButton.isHidden = target == nil
        guard let target = target else { return }

        certificationLabel.isHiddenInStackView = false
        certificationLabel.superview?.isHiddenInStackView = false
        certificationBorderView.isHiddenInStackView = false
        ratingsStack.isHiddenInStackView = false
        if certificationLabel.text?.isEmpty != false {
            certificationLabel.text = "NR"
        }
        updateParentalGuideAccessibility(guide: nil)
        guard TraktAPIProvider.source.token != nil else { return }
        parentalGuideRequest = TraktAPIProvider.provider.request(.parentalGuide(target: target), callbackQueue: .global(qos: .userInitiated)) { [weak self] result in
            let guide = try? result.get().filterSuccessfulStatusCodes().map(ParentalGuide.self, using: TraktAPIProvider.decoder)
            DispatchQueue.main.async { [weak self] in
                guard let self = self, self.parentalGuideRequestID == requestID else { return }
                self.parentalGuideIndicators.configure(guide: guide)
                self.updateParentalGuideAccessibility(guide: guide)
            }
        }
    }

    private func updateParentalGuideAccessibility(guide: ParentalGuide?) {
        let categories = ParentalGuide.Category.allCases.map { category in
            "\(category.title): \(guide?.severity(for: category)?.title ?? String(localized: "Unknown"))"
        }
        certificationButton.accessibilityValue = ([certificationLabel.text ?? String(localized: "Not rated")] + categories).joined(separator: ", ")
    }

    /// Renders the season and episode lines, with the show's title bold and tinted.
    private func makeMetadataMarkdownParser() -> SpoilerMarkdownParser {
        let font = UIFont.preferredFont(forTextStyle: .subheadline, compatibleWith: traitCollection)
        let markdownParser = SpoilerMarkdownParser(font: font,
                                                   color: .label,
                                                   automaticLinkDetectionEnabled: false)
        markdownParser.bold.color = UIColor(asset: .globalTint)
        markdownParser.bold.font = font.bold()
        markdownParser.spoilerStrategy = .hideInlineSpoilers
        return markdownParser
    }

    private func updateSeasonMetadata() {
        guard let media = media else { return }
        guard let show = media.show else { return }
        guard let season = media.season else { return }

        let markdownParser = makeMetadataMarkdownParser()

        // placeholder
        var markdown = "__\(translations.title ?? show.title)__ - \(season.localizedSeasonNumber)"
        if let seasonTitle = translations.seasonTitle ?? season.title {
            markdown = "__\(translations.title ?? show.title)__ - \(seasonTitle)"
        }
        genreLabel.isRedactedByDefault = false
        genreLabel.setAttributedText(markdownParser.parse(markdown))
        genreLabel.numberOfLines = 0
        genreLabel.isHiddenInStackView = false
    }

    private func updateEpisodeMetadata() {
        guard let media = media else { return }
        guard let show = media.show else { return }
        guard let episode = media.episode else { return }

        let markdownParser = makeMetadataMarkdownParser()

        let metadataPrefix = "__\(translations.title ?? show.title)__ \(episode.localizedEpisodeNumber)"
        genreLabel.isRedactedByDefault = false
        genreLabel.setAttributedText(episode.finaleFlagged(markdownParser.parse(metadataPrefix),
                                                           fallbackColor: genreLabel.textColor))

        if let episodeTitle = translations.episodeTitle ?? episode.title {
            let markdown = "\(metadataPrefix) - \(episodeTitle)"
            let attributedText = episode.finaleFlagged(markdownParser.parse(markdown),
                                                       fallbackColor: genreLabel.textColor)
            let episodeTitleRange = (attributedText.string as NSString).range(of: episodeTitle,
                                                                              options: .backwards)
            let redactsEpisodeTitle =
                UserDefaults.standard.bool(forKey: "GeneralSettings.detailepisodetitle") == false &&
                episode.isWatched == false
            displayEpisodeMetadata(attributedText,
                                   redacting: episodeTitleRange,
                                   isRedactedByDefault: redactsEpisodeTitle)
        }
        genreLabel.numberOfLines = 0
        genreLabel.isHiddenInStackView = false
    }

    private func updateEpisodeMetadataRedactionIfNeeded() {
        guard case .episode(let episode, _) = media,
              let episodeTitle = translations.episodeTitle ?? episode.title,
              let attributedText = genreLabel.attributedText else { return }

        let episodeTitleRange = (attributedText.string as NSString).range(of: episodeTitle,
                                                                          options: .backwards)
        guard episodeTitleRange.location != NSNotFound else { return }

        let isRedactedByDefault =
            UserDefaults.standard.bool(forKey: "GeneralSettings.detailepisodetitle") == false &&
            episode.isWatched == false
        if genreLabel.isRedactedByDefault != isRedactedByDefault {
            genreLabel.isRedactedByDefault = isRedactedByDefault
        }
    }

    private func displayEpisodeMetadata(_ attributedText: NSAttributedString,
                                        redacting episodeTitleRange: NSRange,
                                        isRedactedByDefault: Bool) {
        let hasEpisodeTitleRange = episodeTitleRange.location != NSNotFound
        genreLabel.isRedactedByDefault = isRedactedByDefault && hasEpisodeTitleRange
        genreLabel.setAttributedText(attributedText,
                                     redacting: hasEpisodeTitleRange ? episodeTitleRange : nil)
        invalidateIntrinsicContentSize()
    }

    /// For a title card that sits on the backdrop.
    var castsShadow = false {
        didSet {
            clipsToBounds = castsShadow == false
            layer.shadowOpacity = 0
            setNeedsLayout()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()

        if castsShadow {
            castMediaCardShadow(around: bounds)
        }

        for button in genreLabel.subviews where button.isKind(of: UIButton.self) {
            button.removeFromSuperview()
        }
        placeShowButton()

        // Center the indicators on the capital letters rather than the font's line box.
        guard let font = certificationLabel.font else { return }
        let offset = (font.capHeight - font.ascender - font.descender) / 2
        parentalGuideIndicators.transform = CGAffineTransform(translationX: 0, y: offset)
    }

    private func placeShowButton() {
        guard let media = media else { return }
        guard let show = media.show else { return }
        guard let attributedText = genreLabel.attributedText else { return }

        let showText = translations.title ?? show.title

        var subRange: Range<String.Index>?
        for n in showText.split(separator: " ") {
            guard let range = attributedText.string.range(of: n, range: (subRange?.upperBound ?? attributedText.string.startIndex)..<attributedText.string.endIndex) else { return }
            subRange = range
            if let frame = genreLabel.boundingRect(forCharacterRange: NSRange(range, in: attributedText.string)) {
                let button = UIButton(frame: frame)
                // button.backgroundColor = .red.withAlphaComponent(0.3)
                button.addTarget(self,
                                 action: #selector(presentShow),
                                 for: .touchUpInside)
                genreLabel.addSubview(button)
            }
        }
        genreLabel.isUserInteractionEnabled = true
    }

    private func updateQuickActions() {
        guard let media = media else { return }

        mainActionButton.enumerateEventHandlers { action, _, event, _ in
            if let action = action {
                mainActionButton.removeAction(action, for: event)
            }
        }
        secondaryActionButton.enumerateEventHandlers { action, _, event, _ in
            if let action = action {
                secondaryActionButton.removeAction(action, for: event)
            }
        }

        mainActionButton.minimumContentSizeCategory = .medium
        mainActionButton.maximumContentSizeCategory = .extraExtraExtraLarge
        mainActionButton.configuration?.cornerStyle = .large
        secondaryActionButton.minimumContentSizeCategory = .medium
        secondaryActionButton.maximumContentSizeCategory = .extraExtraExtraLarge
        secondaryActionButton.configuration?.cornerStyle = .large

        switch media {
        case .movie(let movie):
            if let watchingItem = WatchingManager.shared.watchingItem, let watchingModel = MediaModel(item: watchingItem), watchingModel == media {
                mainActionButton.configuration?.title = String(localized: "Cancel Check-in")
                mainActionButton.configuration?.image = UIImage(systemName: "nosign")
                mainActionButton.menu = nil
                mainActionButton.addAction(UIAction { [weak self] _ in
                    guard let self = self else { return }
                    media.cancelCheckin()
                    UISelectionFeedbackGenerator().selectionChanged()
                    self.mainActionButton.imageView?.addSymbolEffect(.bounce.down.byLayer, options: .speed(1.3))
                }, for: .touchUpInside)

                secondaryActionButton.configuration?.title = String(localized: "Share")
                secondaryActionButton.configuration?.image = UIImage(systemName: "wave.3.right")
                secondaryActionButton.showsMenuAsPrimaryAction = true
                contextMenuHelper.media = media
                secondaryActionButton.menu = contextMenuHelper.quickShareMenu
                secondaryActionButton.addAction(UIAction { [weak self] _ in
                    guard let self = self else { return }
                    self.contextMenuHelper.media = self.media
                    self.secondaryActionButton.menu = self.contextMenuHelper.quickShareMenu
                    UISelectionFeedbackGenerator().selectionChanged()
                    self.secondaryActionButton.imageView?.addSymbolEffect(.bounce.down.byLayer, options: .speed(1.3))
                }, for: .menuActionTriggered)
                secondaryActionButton.isHidden = false
            } else if movie.isWatched {
                if let rating = media.userRating {
                    mainActionButton.configuration?.title = String(format: NSLocalizedString("Rated %@", comment: ""), "\(rating)")
                    mainActionButton.configuration?.image = UIImage(systemName: "heart.fill")
                } else {
                    mainActionButton.configuration?.title = String(localized: "Rate")
                    mainActionButton.configuration?.image = UIImage(systemName: "heart")
                }
                mainActionButton.showsMenuAsPrimaryAction = true
                contextMenuHelper.media = media
                mainActionButton.menu = contextMenuHelper.media.rateMenu
                mainActionButton.addAction(UIAction { [weak self] _ in
                    guard let self = self else { return }
                    self.contextMenuHelper.media = self.media
                    self.mainActionButton.menu = self.contextMenuHelper.media.rateMenu
                    UISelectionFeedbackGenerator().selectionChanged()
                    self.mainActionButton.imageView?.addSymbolEffect(.bounce.down.byLayer, options: .speed(1.3))
                }, for: .menuActionTriggered)

                secondaryActionButton.configuration?.title = String(localized: "Share")
                secondaryActionButton.configuration?.image = UIImage(systemName: "wave.3.right")
                secondaryActionButton.showsMenuAsPrimaryAction = true
                contextMenuHelper.media = media
                secondaryActionButton.menu = contextMenuHelper.quickShareMenu
                secondaryActionButton.addAction(UIAction { [weak self] _ in
                    guard let self = self else { return }
                    self.contextMenuHelper.media = self.media
                    self.secondaryActionButton.menu = self.contextMenuHelper.quickShareMenu
                    UISelectionFeedbackGenerator().selectionChanged()
                    self.secondaryActionButton.imageView?.addSymbolEffect(.bounce.down.byLayer, options: .speed(1.3))
                }, for: .menuActionTriggered)
            } else {
                mainActionButton.configuration?.title = String(localized: "Track")
                mainActionButton.configuration?.image = UIImage(systemName: "play")
                mainActionButton.showsMenuAsPrimaryAction = true
                contextMenuHelper.media = media
                mainActionButton.menu = contextMenuHelper.quickTrackMenu
                mainActionButton.addAction(UIAction { [weak self] _ in
                    guard let self = self else { return }
                    self.contextMenuHelper.media = self.media
                    self.mainActionButton.menu = self.contextMenuHelper.quickTrackMenu
                    UISelectionFeedbackGenerator().selectionChanged()
                    self.mainActionButton.imageView?.addSymbolEffect(.bounce.down.byLayer, options: .speed(1.3))
                }, for: .menuActionTriggered)

                secondaryActionButton.configuration?.title = String(localized: "Stack")
                secondaryActionButton.configuration?.image = UIImage(systemName: "rectangle.stack")
                secondaryActionButton.showsMenuAsPrimaryAction = true
                contextMenuHelper.media = media
                secondaryActionButton.menu = contextMenuHelper.quickStackMenu
                secondaryActionButton.addAction(UIAction { [weak self] _ in
                    guard let self = self else { return }
                    self.contextMenuHelper.media = self.media
                    self.secondaryActionButton.menu = self.contextMenuHelper.quickStackMenu
                    UISelectionFeedbackGenerator().selectionChanged()
                    self.secondaryActionButton.imageView?.addSymbolEffect(.bounce.down.byLayer, options: .speed(1.3))
                }, for: .menuActionTriggered)
            }
        case .show(let show):
            if show.isInToWatch {
                show.mediaModel.progress { [weak self] progress in
                    guard let self = self else { return }
                    if let progress = progress, let nextEpisode = progress.nextEpisodeToWatch {
                        DispatchQueue.main.async { [weak self] in
                            guard let self = self else { return }
                            self.mainActionButton.configuration?.titleAlignment = .center
                            self.mainActionButton.configuration?.title = String(localized: "show.nextEpisode")
                            if let firstAired = nextEpisode.firstAired, firstAired > Date() {
                                self.mainActionButton.configuration?.subtitle = CalendarRelativeDateFormatter.string(for: firstAired)
                            } else {
                                self.mainActionButton.configuration?.subtitle = nextEpisode.localizedEpisodeNumber
                            }
                            self.mainActionButton.configuration?.image = nil
                            self.mainActionButton.menu = nil
                            self.mainActionButton.addAction(UIAction(handler: { [weak self] _ in
                                guard let self = self else { return }
                                self.present(media: nextEpisode.mediaModel(given: show))
                                UISelectionFeedbackGenerator().selectionChanged()
                                self.mainActionButton.imageView?.addSymbolEffect(.bounce.down.byLayer, options: .speed(1.3))
                            }), for: .touchUpInside)
                            self.applyQuickActionButtonMultilineTitleStyle(self.mainActionButton)
                            self.invalidateIntrinsicContentSize()
                        }
                    } else {
                        TraktAPIProvider.provider.request(.nextEpisode(id: show.identifiers.trakt!),
                                                          callbackQueue: DispatchQueue.global(qos: .userInitiated)) { [weak self] result in
                            guard let self = self else { return }
                            switch result {
                            case .success(let moyaResponse):
                                do {
                                    let response = try moyaResponse.filterSuccessfulStatusCodes()

                                    let nextEpisode = try response.map(Episode.self, using: TraktAPIProvider.decoder)

                                    DispatchQueue.main.async { [weak self] in
                                        guard let self = self else { return }
                                        self.mainActionButton.configuration?.titleAlignment = .center
                                        self.mainActionButton.configuration?.title = String(localized: "show.nextEpisode")
                                        if let firstAired = nextEpisode.firstAired {
                                            self.mainActionButton.configuration?.subtitle = CalendarRelativeDateFormatter.string(for: firstAired)
                                        } else {
                                            self.mainActionButton.configuration?.subtitle = nextEpisode.localizedEpisodeNumber
                                        }
                                        self.mainActionButton.configuration?.image = nil
                                        self.mainActionButton.menu = nil
                                        self.mainActionButton.addAction(UIAction(handler: { [weak self] _ in
                                            guard let self = self else { return }
                                            self.present(media: nextEpisode.mediaModel(given: show))
                                            UISelectionFeedbackGenerator().selectionChanged()
                                            self.mainActionButton.imageView?.addSymbolEffect(.bounce.down.byLayer, options: .speed(1.3))
                                        }), for: .touchUpInside)
                                        self.applyQuickActionButtonMultilineTitleStyle(self.mainActionButton)
                                        self.invalidateIntrinsicContentSize()
                                    }
                                } catch {
                                    DispatchQueue.main.async { [weak self] in
                                        guard let self = self else { return }
                                        self.mainActionButton.configuration?.title = String(localized: "Track")
                                        self.mainActionButton.configuration?.image = UIImage(systemName: "play")
                                        self.mainActionButton.showsMenuAsPrimaryAction = true
                                        self.contextMenuHelper.media = media
                                        self.mainActionButton.menu = self.contextMenuHelper.quickTrackMenu
                                        self.mainActionButton.addAction(UIAction { [weak self] _ in
                                            guard let self = self else { return }
                                            self.contextMenuHelper.media = self.media
                                            self.mainActionButton.menu = self.contextMenuHelper.quickTrackMenu
                                            UISelectionFeedbackGenerator().selectionChanged()
                                            self.mainActionButton.imageView?.addSymbolEffect(.bounce.down.byLayer, options: .speed(1.3))
                                        }, for: .menuActionTriggered)
                                        self.applyQuickActionButtonMultilineTitleStyle(self.mainActionButton)
                                        self.invalidateIntrinsicContentSize()
                                    }
                                }
                            case .failure:
                                DispatchQueue.main.async { [weak self] in
                                    guard let self = self else { return }
                                    self.mainActionButton.configuration?.title = String(localized: "Track")
                                    self.mainActionButton.configuration?.image = UIImage(systemName: "play")
                                    self.mainActionButton.showsMenuAsPrimaryAction = true
                                    self.contextMenuHelper.media = media
                                    self.mainActionButton.menu = self.contextMenuHelper.quickTrackMenu
                                    self.mainActionButton.addAction(UIAction { [weak self] _ in
                                        guard let self = self else { return }
                                        self.contextMenuHelper.media = self.media
                                        self.mainActionButton.menu = self.contextMenuHelper.quickTrackMenu
                                        UISelectionFeedbackGenerator().selectionChanged()
                                        self.mainActionButton.imageView?.addSymbolEffect(.bounce.down.byLayer, options: .speed(1.3))
                                    }, for: .menuActionTriggered)
                                    self.applyQuickActionButtonMultilineTitleStyle(self.mainActionButton)
                                    self.invalidateIntrinsicContentSize()
                                }
                            }
                        }
                    }
                }

                secondaryActionButton.configuration?.title = String(localized: "Share")
                secondaryActionButton.configuration?.image = UIImage(systemName: "wave.3.right")
                secondaryActionButton.showsMenuAsPrimaryAction = true
                contextMenuHelper.media = media
                secondaryActionButton.menu = contextMenuHelper.quickShareMenu
                secondaryActionButton.addAction(UIAction { [weak self] _ in
                    guard let self = self else { return }
                    self.contextMenuHelper.media = self.media
                    self.secondaryActionButton.menu = self.contextMenuHelper.quickShareMenu
                    UISelectionFeedbackGenerator().selectionChanged()
                    self.secondaryActionButton.imageView?.addSymbolEffect(.bounce.down.byLayer, options: .speed(1.3))
                }, for: .menuActionTriggered)
            } else if show.isHiddenFromProgress {
                mainActionButton.configuration?.title = String(localized: "Unhide")
                mainActionButton.configuration?.image = UIImage(systemName: "eye.circle")
                mainActionButton.menu = nil
                mainActionButton.addAction(UIAction { [weak self] _ in
                    guard let self = self else { return }
                    media.unhideShow()
                    UISelectionFeedbackGenerator().selectionChanged()
                    self.mainActionButton.imageView?.addSymbolEffect(.bounce.down.byLayer, options: .speed(1.3))
                }, for: .touchUpInside)

                secondaryActionButton.configuration?.title = String(localized: "Stack")
                secondaryActionButton.configuration?.image = UIImage(systemName: "rectangle.stack")
                secondaryActionButton.showsMenuAsPrimaryAction = true
                contextMenuHelper.media = media
                secondaryActionButton.menu = contextMenuHelper.quickStackMenu
                secondaryActionButton.addAction(UIAction { [weak self] _ in
                    guard let self = self else { return }
                    self.contextMenuHelper.media = self.media
                    self.secondaryActionButton.menu = self.contextMenuHelper.quickStackMenu
                    UISelectionFeedbackGenerator().selectionChanged()
                    self.secondaryActionButton.imageView?.addSymbolEffect(.bounce.down.byLayer, options: .speed(1.3))
                }, for: .menuActionTriggered)
            } else if show.isCompleted {
                mainActionButton.configuration?.title = String(localized: "Rewatch")
                mainActionButton.configuration?.image = UIImage(systemName: "backward.circle")
                mainActionButton.menu = nil
                mainActionButton.addAction(UIAction { [weak self] _ in
                    guard let self = self else { return }
                    media.startRewatchingShow()
                    UISelectionFeedbackGenerator().selectionChanged()
                    self.mainActionButton.imageView?.addSymbolEffect(.bounce.down.byLayer, options: .speed(1.3))
                }, for: .touchUpInside)

                if let rating = media.userRating {
                    secondaryActionButton.configuration?.title = String(format: NSLocalizedString("Rated %@", comment: ""), "\(rating)")
                    secondaryActionButton.configuration?.image = UIImage(systemName: "heart.fill")
                } else {
                    secondaryActionButton.configuration?.title = String(localized: "Rate")
                    secondaryActionButton.configuration?.image = UIImage(systemName: "heart")
                }
                secondaryActionButton.showsMenuAsPrimaryAction = true
                contextMenuHelper.media = media
                secondaryActionButton.menu = contextMenuHelper.media.rateMenu
                secondaryActionButton.addAction(UIAction { [weak self] _ in
                    guard let self = self else { return }
                    self.contextMenuHelper.media = self.media
                    self.secondaryActionButton.menu = self.contextMenuHelper.media.rateMenu
                    UISelectionFeedbackGenerator().selectionChanged()
                    self.secondaryActionButton.imageView?.addSymbolEffect(.bounce.down.byLayer, options: .speed(1.3))
                }, for: .menuActionTriggered)
            } else {
                mainActionButton.configuration?.title = String(localized: "Track")
                mainActionButton.configuration?.image = UIImage(systemName: "play")
                mainActionButton.showsMenuAsPrimaryAction = true
                contextMenuHelper.media = media
                mainActionButton.menu = contextMenuHelper.quickTrackMenu
                mainActionButton.addAction(UIAction { [weak self] _ in
                    guard let self = self else { return }
                    self.contextMenuHelper.media = self.media
                    self.mainActionButton.menu = self.contextMenuHelper.quickTrackMenu
                    UISelectionFeedbackGenerator().selectionChanged()
                    self.mainActionButton.imageView?.addSymbolEffect(.bounce.down.byLayer, options: .speed(1.3))
                }, for: .menuActionTriggered)

                secondaryActionButton.configuration?.title = String(localized: "Stack")
                secondaryActionButton.configuration?.image = UIImage(systemName: "rectangle.stack")
                secondaryActionButton.showsMenuAsPrimaryAction = true
                contextMenuHelper.media = media
                secondaryActionButton.menu = contextMenuHelper.quickStackMenu
                secondaryActionButton.addAction(UIAction { [weak self] _ in
                    guard let self = self else { return }
                    self.contextMenuHelper.media = self.media
                    self.secondaryActionButton.menu = self.contextMenuHelper.quickStackMenu
                    UISelectionFeedbackGenerator().selectionChanged()
                    self.secondaryActionButton.imageView?.addSymbolEffect(.bounce.down.byLayer, options: .speed(1.3))
                }, for: .menuActionTriggered)
            }
        case .episode(let episode, _):
            if let watchingItem = WatchingManager.shared.watchingItem, let watchingModel = MediaModel(item: watchingItem), watchingModel == media {
                mainActionButton.configuration?.title = String(localized: "Cancel Check-in")
                mainActionButton.configuration?.image = UIImage(systemName: "nosign")
                mainActionButton.menu = nil
                mainActionButton.addAction(UIAction { [weak self] _ in
                    guard let self = self else { return }
                    media.cancelCheckin()
                    UISelectionFeedbackGenerator().selectionChanged()
                    self.mainActionButton.imageView?.addSymbolEffect(.bounce.down.byLayer, options: .speed(1.3))
                }, for: .touchUpInside)

                secondaryActionButton.configuration?.title = String(localized: "Share")
                secondaryActionButton.configuration?.image = UIImage(systemName: "wave.3.right")
                secondaryActionButton.showsMenuAsPrimaryAction = true
                contextMenuHelper.media = media
                secondaryActionButton.menu = contextMenuHelper.quickShareMenu
                secondaryActionButton.addAction(UIAction { [weak self] _ in
                    guard let self = self else { return }
                    self.contextMenuHelper.media = self.media
                    self.secondaryActionButton.menu = self.contextMenuHelper.quickShareMenu
                    UISelectionFeedbackGenerator().selectionChanged()
                    self.secondaryActionButton.imageView?.addSymbolEffect(.bounce.down.byLayer, options: .speed(1.3))
                }, for: .menuActionTriggered)
                secondaryActionButton.isHidden = false
            } else if episode.isWatched {
                if let rating = media.userRating {
                    mainActionButton.configuration?.title = String(format: NSLocalizedString("Rated %@", comment: ""), "\(rating)")
                    mainActionButton.configuration?.image = UIImage(systemName: "heart.fill")
                } else {
                    mainActionButton.configuration?.title = String(localized: "Rate")
                    mainActionButton.configuration?.image = UIImage(systemName: "heart")
                }
                mainActionButton.showsMenuAsPrimaryAction = true
                contextMenuHelper.media = media
                mainActionButton.menu = contextMenuHelper.media.rateMenu
                mainActionButton.addAction(UIAction { [weak self] _ in
                    guard let self = self else { return }
                    self.contextMenuHelper.media = self.media
                    self.mainActionButton.menu = self.contextMenuHelper.media.rateMenu
                    UISelectionFeedbackGenerator().selectionChanged()
                    self.mainActionButton.imageView?.addSymbolEffect(.bounce.down.byLayer, options: .speed(1.3))
                }, for: .menuActionTriggered)

                secondaryActionButton.configuration?.title = String(localized: "Share")
                secondaryActionButton.configuration?.image = UIImage(systemName: "wave.3.right")
                secondaryActionButton.showsMenuAsPrimaryAction = true
                contextMenuHelper.media = media
                secondaryActionButton.menu = contextMenuHelper.quickShareMenu
                secondaryActionButton.addAction(UIAction { [weak self] _ in
                    guard let self = self else { return }
                    self.contextMenuHelper.media = self.media
                    self.secondaryActionButton.menu = self.contextMenuHelper.quickShareMenu
                    UISelectionFeedbackGenerator().selectionChanged()
                    self.secondaryActionButton.imageView?.addSymbolEffect(.bounce.down.byLayer, options: .speed(1.3))
                }, for: .menuActionTriggered)
                secondaryActionButton.isHidden = false
            } else {
                mainActionButton.configuration?.title = String(localized: "Track")
                mainActionButton.configuration?.image = UIImage(systemName: "play")
                mainActionButton.showsMenuAsPrimaryAction = true
                contextMenuHelper.media = media
                mainActionButton.menu = contextMenuHelper.quickTrackMenu
                mainActionButton.addAction(UIAction { [weak self] _ in
                    guard let self = self else { return }
                    self.contextMenuHelper.media = self.media
                    self.mainActionButton.menu = self.contextMenuHelper.quickTrackMenu
                    UISelectionFeedbackGenerator().selectionChanged()
                    self.mainActionButton.imageView?.addSymbolEffect(.bounce.down.byLayer, options: .speed(1.3))
                }, for: .menuActionTriggered)

                secondaryActionButton.isHidden = true
            }
        case .season:
            mainActionButton.configuration?.title = String(localized: "Track")
            mainActionButton.configuration?.image = UIImage(systemName: "play")
            mainActionButton.showsMenuAsPrimaryAction = true
            contextMenuHelper.media = media
            mainActionButton.menu = contextMenuHelper.quickTrackMenu
            mainActionButton.addAction(UIAction { [weak self] _ in
                guard let self = self else { return }
                self.contextMenuHelper.media = self.media
                self.mainActionButton.menu = self.contextMenuHelper.quickTrackMenu
                UISelectionFeedbackGenerator().selectionChanged()
                self.mainActionButton.imageView?.addSymbolEffect(.bounce.down.byLayer, options: .speed(1.3))
            }, for: .menuActionTriggered)

            secondaryActionButton.configuration?.title = String(localized: "Stack")
            secondaryActionButton.configuration?.image = UIImage(systemName: "rectangle.stack")
            secondaryActionButton.showsMenuAsPrimaryAction = true
            contextMenuHelper.media = media
            secondaryActionButton.menu = contextMenuHelper.quickStackMenu
            secondaryActionButton.addAction(UIAction { [weak self] _ in
                guard let self = self else { return }
                self.contextMenuHelper.media = self.media
                self.secondaryActionButton.menu = self.contextMenuHelper.quickStackMenu
                UISelectionFeedbackGenerator().selectionChanged()
                self.secondaryActionButton.imageView?.addSymbolEffect(.bounce.down.byLayer, options: .speed(1.3))
            }, for: .menuActionTriggered)
        case .list:
            fatalError()
        case .showProgress:
            fatalError()
        }
        applyQuickActionButtonMultilineTitleStyle(mainActionButton)
        applyQuickActionButtonMultilineTitleStyle(secondaryActionButton)
        invalidateIntrinsicContentSize()
    }

    @objc func presentShow() {
        guard let delegate = delegate else { return }
        switch media! {
        case .episode, .season:
            delegate.titleCardView(self, action: .presentShow)
        default:
            return
        }
    }

    func present(media: MediaModel) {
        guard let delegate = delegate else { return }
        delegate.titleCardView(self, action: .presentMedia(media))
    }

    private func cancelCancellable() {
        if let cancellable = cancellable {
            cancellable.cancel()
        }
    }

    private func fetchStingerFor(service: TmdbAPIService) -> Cancellable {
        return TmdbAPIProvider.provider.request(service, callbackQueue: DispatchQueue.global(qos: .utility)) { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .success(let moyaResponse):
                do {
                    let response = try moyaResponse.filterSuccessfulStatusCodes()

                    let keywords = try response.map(Keywords.self, using: TraktAPIProvider.decoder).keywords.map { $0.name }

                    DispatchQueue.main.async {
                        let stingerMap: [(String, String)] = [
                            ("beforecreditsstinger", String(localized: "credits.before")),
                            ("duringcreditsstinger", String(localized: "credits.during")),
                            ("aftercreditsstinger", String(localized: "credits.after"))
                        ]

                        let found = stingerMap
                            .filter { keywords.contains($0.0) }
                            .map { $0.1 }

                        if found.isEmpty {
                            self.stingerLabel.text = String(localized: "No stinger reported (yet)")
                            self.stingerLabel.alpha = 0.0
                        } else {
                            let joined = found.formatted(.list(type: .and).locale(.ripppleDisplay))
                            self.stingerLabel.text = String(format: NSLocalizedString("incl. %@-credits stinger%@", comment: ""), "\(joined)", "\(found.count > 1 ? "s" : "")")
                            self.stingerLabel.alpha = 1.0
                        }
                        self.invalidateIntrinsicContentSize()
                    }
                } catch {
                    print("Keywords (tmdb) request JSON mapping failed! \(error)")
                }
            case .failure(let error):
                print("Keywords (tmdb) request failure \(error)")
            }
        }
    }

    fileprivate func share() {
        guard let media = media else { return }
        guard let sharedURL = media.traktWebsiteMediaLink else { return }
        let activityViewController = UIActivityViewController(activityItems: [sharedURL], applicationActivities: nil)
        UIApplication.shared.present(activityViewController)
    }

    private func updateRuntimeDisplay() {
        let mode = UserDefaults.standard.bool(forKey: "MediaTitleTableViewCell.runtime.mode")

        if mode == true {
            switch media! {
            case .movie(let movie):
                let runtime = movie.runtime ?? 0
                let hours = runtime / 60
                let minutes = runtime % 60
                if hours > 0 {
                    runtimeLabel.text = String(format: NSLocalizedString("%@h %@m", comment: ""), String(hours), String(minutes))
                } else {
                    runtimeLabel.text = String(format: NSLocalizedString("%@m", comment: ""), String(minutes))
                }
            case .show(let show):
                let runtime = show.runtime ?? 0
                let hours = runtime / 60
                let minutes = runtime % 60
                if hours > 0 {
                    runtimeLabel.text = String(format: NSLocalizedString("%@h %@m", comment: ""), String(hours), String(minutes))
                } else {
                    runtimeLabel.text = String(format: NSLocalizedString("%@m", comment: ""), String(minutes))
                }
            case .episode(let episode, let show):
                let runtime = episode.runtime ?? show.runtime ?? 0
                let hours = runtime / 60
                let minutes = runtime % 60
                if hours > 0 {
                    runtimeLabel.text = String(format: NSLocalizedString("%@h %@m", comment: ""), String(hours), String(minutes))
                } else {
                    runtimeLabel.text = String(format: NSLocalizedString("%@m", comment: ""), String(minutes))
                }
            case .season(_, let show):
                let runtime = show.runtime ?? 0
                let hours = runtime / 60
                let minutes = runtime % 60
                if hours > 0 {
                    runtimeLabel.text = String(format: NSLocalizedString("%@h %@m", comment: ""), String(hours), String(minutes))
                } else {
                    runtimeLabel.text = String(format: NSLocalizedString("%@m", comment: ""), String(minutes))
                }
            default:
                break
            }
        } else {
            switch media! {
            case .movie(let movie):
                runtimeLabel.text = String(format: NSLocalizedString("%@ min", comment: ""), "\(movie.runtime ?? 0)")
            case .show(let show):
                runtimeLabel.text = String(format: NSLocalizedString("%@ min", comment: ""), "\(show.runtime ?? 0)")
            case .episode(let episode, let show):
                runtimeLabel.text = String(format: NSLocalizedString("%@ min", comment: ""), "\(episode.runtime ?? show.runtime ?? 0)")
            case .season(_, let show):
                runtimeLabel.text = String(format: NSLocalizedString("%@ min", comment: ""), "\(show.runtime ?? 0)")
            default:
                break
            }
        }
        invalidateIntrinsicContentSize()
    }

    @IBAction func ageRatingCertificationButtonTouchedUpInside(_ sender: Any) {
        guard let delegate = delegate else { return }
        delegate.titleCardView(self, action: .presentCertifications)
    }

    @IBAction func runtimeButtonTouchedUpInside(_ sender: Any) {
        let mode = UserDefaults.standard.bool(forKey: "MediaTitleTableViewCell.runtime.mode")

        UserDefaults.standard.set(!mode,
                                  forKey: "MediaTitleTableViewCell.runtime.mode")
        UserDefaults.standard.synchronize()

        updateRuntimeDisplay()
    }

    private static let monoFresh = UIImage(resource: .rottenTomatoesFresh).mono
    private static let monoPositive = UIImage(resource: .rottenTomatoesPositiveAudience).mono

    private func fetchRatingsFor(type: TraktObjectType) {
        rottenTomatoesAudienceRating.text = "--%"
        rottenTomatoesCriticsRating.text = "--%"
        rottentTomatoesCriticsImage.image = MediaTitleCardView.monoFresh
        rottenTomatoesAudienceImage.image = MediaTitleCardView.monoPositive
        TraktAPIProvider.provider.request(.ratings(type: type), callbackQueue: DispatchQueue.global(qos: .userInitiated)) { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .success(let moyaResponse):
                do {
                    let response = try moyaResponse.filterSuccessfulStatusCodes()

                    let ratings = try response.map(Ratings.self, using: TraktAPIProvider.decoder)

                    DispatchQueue.main.async {
                        if let rating = ratings.rottenTomatoes.rating {
                            self.rottenTomatoesCriticsRating.countFromCurrentValueTo(CGFloat(rating),
                                                                                     withDuration: 0.7)
                            UIView.transition(with: self.rottentTomatoesCriticsImage,
                                              duration: 0.7,
                                              options: .transitionCrossDissolve,
                                              animations: {
                                                  if let state = ratings.rottenTomatoes.state {
                                                      switch state {
                                                      case "fresh":
                                                          self.rottentTomatoesCriticsImage.image = UIImage(resource: ImageResource.rottenTomatoesFresh)
                                                      case "certified":
                                                          self.rottentTomatoesCriticsImage.image = UIImage(resource: ImageResource.rottenTomatoesCertifiedFreshSmall)
                                                      case "rotten":
                                                          self.rottentTomatoesCriticsImage.image = UIImage(resource: ImageResource.rottenTomatoesRotten)
                                                      default:
                                                          // Fallback
                                                          if rating >= 75 {
                                                              // certified fresh
                                                              self.rottentTomatoesCriticsImage.image = UIImage(resource: ImageResource.rottenTomatoesCertifiedFreshSmall)
                                                          } else if rating >= 60 {
                                                              // fresh
                                                              self.rottentTomatoesCriticsImage.image = UIImage(resource: ImageResource.rottenTomatoesFresh)
                                                          } else {
                                                              // rotten
                                                              self.rottentTomatoesCriticsImage.image = UIImage(resource: ImageResource.rottenTomatoesRotten)
                                                          }
                                                      }
                                                  }
                                              })
                        } else {
                            self.rottenTomatoesCriticsRating.text = "--%"
                        }
                        if let userRating = ratings.rottenTomatoes.userRating {
                            self.rottenTomatoesAudienceRating.countFromCurrentValueTo(CGFloat(userRating),
                                                                                      withDuration: 0.7)
                            UIView.transition(with: self.rottenTomatoesAudienceImage,
                                              duration: 0.7,
                                              options: .transitionCrossDissolve,
                                              animations: {
                                                  if let state = ratings.rottenTomatoes.userState {
                                                      switch state {
                                                      case "upright":
                                                          self.rottenTomatoesAudienceImage.image = UIImage(resource: ImageResource.rottenTomatoesPositiveAudience)
                                                      case "certified":
                                                          self.rottenTomatoesAudienceImage.image = UIImage(resource: ImageResource.rottenTomatoesVerifiedHotSmall)
                                                      case "spilled":
                                                          self.rottenTomatoesAudienceImage.image = UIImage(resource: ImageResource.rottenTomatoesNegativeAudience)
                                                      default:
                                                          // Fallback
                                                          if userRating >= 90 {
                                                              // verified hot
                                                              self.rottenTomatoesAudienceImage.image = UIImage(resource: ImageResource.rottenTomatoesVerifiedHotSmall)
                                                          } else if userRating >= 60 {
                                                              // upright
                                                              self.rottenTomatoesAudienceImage.image = UIImage(resource: ImageResource.rottenTomatoesPositiveAudience)
                                                          } else {
                                                              // spilled
                                                              self.rottenTomatoesAudienceImage.image = UIImage(resource: ImageResource.rottenTomatoesNegativeAudience)
                                                          }
                                                      }
                                                  }
                                              })
                        } else {
                            self.rottenTomatoesAudienceRating.text = "--%"
                        }
                    }
                } catch {
                    print("Ratings request JSON mapping failed! \(error)")
                }
            case .failure(let error):
                print("Ratings request failure \(error)")
            }
        }
    }
}

extension UIImage {
    var mono: UIImage? {
        let context = CIContext(options: nil)
        guard let currentFilter = CIFilter(name: "CIPhotoEffectTonal") else { return self }
        currentFilter.setValue(CIImage(image: self), forKey: kCIInputImageKey)
        if let output = currentFilter.outputImage,
           let cgImage = context.createCGImage(output, from: output.extent) {
            return UIImage(cgImage: cgImage, scale: scale, orientation: imageOrientation)
        }
        return self
    }
}

extension UIFont {
    static func preferredMonospacedFont(for style: TextStyle, weight: Weight) -> UIFont {
        let metrics = UIFontMetrics(forTextStyle: style)
        // The metrics scale from the default size, so the base font must not already be scaled.
        let desc = UIFontDescriptor.preferredFontDescriptor(withTextStyle: style,
                                                            compatibleWith: UITraitCollection(preferredContentSizeCategory: .large))
        let font = UIFont.monospacedDigitSystemFont(ofSize: desc.pointSize, weight: weight)
        return metrics.scaledFont(for: font)
    }
}

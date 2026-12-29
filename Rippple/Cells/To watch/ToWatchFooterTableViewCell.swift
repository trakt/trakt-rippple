//
//  ToWatchFooterTableViewCell.swift
//  Rippple
//
//  Created by Kevin Cador on 27/04/2021.
//  Copyright © Trakt. All rights reserved.
//

import Receiver
import UIKit

final class ToWatchFooterTableViewCell: TintedCanvasTableViewCell {
    @IBOutlet var emoji: UILabel!
    @IBOutlet var title: UILabel!
    @IBOutlet var label: UILabel!
    @IBOutlet var card: UIView!

    private let disposeBag = DisposeBag()

    private let linksButton = UIButton(type: .custom)

    var linksMenu: UIMenu? {
        get { linksButton.menu }
        set { linksButton.menu = newValue }
    }

    enum Mode {
        case episodes
        case movies
    }

    private struct Content {
        let title: String
        let text: NSAttributedString
    }

    private var content: Content?

    var mode: Mode! {
        didSet {
            guard mode != oldValue else { return }
            emoji.text = nil
            emoji.isHidden = true
            label.text = nil
            title.text = nil
            if mode == .episodes {
                let showStats: ([MediaModel]) -> Void = { [weak self] models in
                    guard let self = self else { return }

                    let showCount = models.count
                    var episodeCount = 0
                    var timeToWatch = 0
                    for model in models {
                        switch model {
                        case .showProgress(let show, let progress):
                            let runtime = show.runtime ?? progress.nextEpisodeToWatch?.runtime ?? 40
                            let episodesForShow: Int
                            if progress.toRewatchCount > 0 {
                                episodesForShow = progress.toRewatchCount
                            } else {
                                episodesForShow = max(1, progress.behind)
                            }
                            episodeCount += episodesForShow
                            timeToWatch += episodesForShow * runtime
                        default:
                            break
                        }
                    }
                    let dateFormatter = DateComponentsFormatter()
                    dateFormatter.unitsStyle = .full
                    dateFormatter.allowedUnits = [.day, .hour, .minute]
                    var calendar = Calendar.current
                    calendar.locale = Locale.ripppleDisplay
                    dateFormatter.calendar = calendar

                    let totalShowsChecked = EpisodeToWatchManager.shared.displayedShows?.count ?? 0
                    let hiddenShows = HiddenMediaManager.shared.showsHiddenFromProgressCount
                    let completedShows = CompletedShowsManager.shared.completedShowCount
                    let droppedShows = DroppedShowsManager.shared.droppedShowsCount
                    let showsToWatchCount = EpisodeToWatchManager.shared.displayedShows?.filter { show in
                        show.isHiddenFromProgress != true &&
                            show.isCompleted != true &&
                            show.isDropped != true
                    }.count ?? showCount
                    let sourceNames = EpisodeToWatchManager.shared.displayedShowsInList?
                        .filter { PinnedShowsManager.shared.pinnedShows.isEmpty == false || $0.name != "Pinned" }
                        .filter { models.isEmpty || $0.shows.isEmpty == false }
                        .map { $0.name.emojiUnescapedString } ?? []

                    // Counts up while a refresh runs, ending on the total.
                    let showsLeftToCheck = EpisodeToWatchManager.shared.previewShowsLeftToCheck ?? 0
                    let checkedShows = Self.counted(max(totalShowsChecked - showsLeftToCheck, 0), singular: "show")
                    var lines = [String(format: NSLocalizedString("We checked %@%@.", comment: ""), "\(checkedShows)", "\(Self.sourceSuffix(sourceNames))")]
                    var highlightedText = [checkedShows] + sourceNames

                    var excludedShows = [String]()
                    if hiddenShows > 0 {
                        excludedShows.append(String(format: NSLocalizedString("%@ hidden %@", comment: ""), "\(hiddenShows)", "\(Self.pluralized("show", count: hiddenShows))"))
                        highlightedText.append(String(format: NSLocalizedString("%@ hidden", comment: ""), "\(hiddenShows)"))
                    }
                    if completedShows > 0 {
                        excludedShows.append(String(format: NSLocalizedString("%@ completed %@", comment: ""), "\(completedShows)", "\(Self.pluralized("show", count: completedShows))"))
                        highlightedText.append(String(format: NSLocalizedString("%@ completed", comment: ""), "\(completedShows)"))
                    }
                    if droppedShows > 0 {
                        excludedShows.append(String(format: NSLocalizedString("%@ dropped %@", comment: ""), "\(droppedShows)", "\(Self.pluralized("show", count: droppedShows))"))
                        highlightedText.append(String(format: NSLocalizedString("%@ dropped", comment: ""), "\(droppedShows)"))
                    }

                    let remainingShows = Self.remaining(count: showsToWatchCount, singular: "show")
                    let repeatsCheckedShowCount = showsToWatchCount == totalShowsChecked
                    var availabilitySentences = [String]()
                    if excludedShows.isEmpty == false {
                        if repeatsCheckedShowCount {
                            availabilitySentences.append(String(format: NSLocalizedString("We excluded %@.", comment: ""), "\(Self.joined(excludedShows))"))
                        } else {
                            availabilitySentences.append(String(format: NSLocalizedString("After excluding %@, %@.", comment: ""), "\(Self.joined(excludedShows))", "\(remainingShows.lowercased())"))
                        }
                    } else if repeatsCheckedShowCount == false {
                        availabilitySentences.append("\(remainingShows).")
                    }
                    highlightedText.append(Self.counted(showsToWatchCount, singular: "show"))

                    // While checking, the first line's count is still climbing, so it can't be what "those" refers to.
                    let needsStandaloneAvailability = (repeatsCheckedShowCount && excludedShows.isEmpty == false) ||
                        (showsLeftToCheck > 0 && availabilitySentences.isEmpty)
                    if models.isEmpty == false {
                        if needsStandaloneAvailability {
                            availabilitySentences.append(String(format: NSLocalizedString("%@ %@ episodes ready to watch.", comment: ""), "\(Self.counted(showCount, singular: "show"))", "\(showCount == 1 ? "has" : "have")"))
                            highlightedText.append(Self.counted(showCount, singular: "show"))
                        } else if showsToWatchCount == 1, showCount == 1 {
                            availabilitySentences.append(String(localized: "It has episodes ready to watch."))
                        } else if showCount == 1 {
                            availabilitySentences.append(String(localized: "One of them has episodes ready to watch."))
                        } else {
                            availabilitySentences.append(String(format: NSLocalizedString("Of those, %@ have episodes ready to watch.", comment: ""), "\(showCount)"))
                            highlightedText.append("\(showCount)")
                        }
                    }
                    if availabilitySentences.isEmpty == false {
                        lines.append(availabilitySentences.joined(separator: " "))
                    }

                    if models.isEmpty == false,
                       let duration = dateFormatter.string(from: TimeInterval(timeToWatch * 60)) {
                        lines.append(String(format: NSLocalizedString("About %@ in total.", comment: ""), "\(duration)"))
                        highlightedText.append(duration)
                    }

                    let attributedString = ToWatchFooterTableViewCell.footerText(lines: lines, highlightedText: highlightedText)

                    let content = Content(title: String(format: NSLocalizedString("%@ to watch", comment: ""), "\(ToWatchFooterTableViewCell.counted(episodeCount, singular: "episode"))"),
                                          text: attributedString)

                    DispatchQueue.main.async {
                        self.content = content
                        self.applyContent()
                    }
                }
                onEpisodeToWatchChangedReceiver.listen(to: showStats).disposed(by: disposeBag)
                onEpisodeToWatchPreviewChangedReceiver.listen(to: showStats).disposed(by: disposeBag)
                onEpisodeToWatchShowsLeftToCheckChangedReceiver.listen { _ in
                    showStats(EpisodeToWatchManager.shared.filteredMediaModels)
                }.disposed(by: disposeBag)
            } else {
                onMovieToWatchChangedReceiver.listen { [weak self] models in
                    guard let self = self else { return }
                    let movieCount = models.count
                    var timeToWatch = 0
                    for model in models {
                        switch model {
                        case .movie(let movie):
                            timeToWatch += movie.runtime ?? 90
                        default:
                            break
                        }
                    }
                    let dateFormatter = DateComponentsFormatter()
                    dateFormatter.unitsStyle = .full
                    dateFormatter.allowedUnits = [.day, .hour, .minute]
                    var calendar = Calendar.current
                    calendar.locale = Locale.ripppleDisplay
                    dateFormatter.calendar = calendar

                    let sourceNames = MovieToWatchManager.shared.moviesInList?
                        .filter { $0.shows.isEmpty == false || (models.isEmpty && $0.source != "pinned") }
                        .map { $0.name.emojiUnescapedString } ?? []
                    var highlightedText = sourceNames
                    let lines: [String]

                    if models.isEmpty {
                        let checkedSources = sourceNames.isEmpty
                            ? "We checked for movies."
                            : String(format: NSLocalizedString("We checked your %@ %@.", comment: ""), "\(Self.joined(sourceNames))", "\(Self.pluralized("list", count: sourceNames.count))")
                        lines = [checkedSources]
                    } else {
                        let movies = Self.counted(movieCount, singular: "movie")
                        var resultLines = [String(format: NSLocalizedString("We found %@%@.", comment: ""), "\(movies)", "\(Self.sourceSuffix(sourceNames))")]
                        highlightedText.append(movies)
                        if let duration = dateFormatter.string(from: TimeInterval(timeToWatch * 60)) {
                            resultLines.append(String(format: NSLocalizedString("About %@ in total.", comment: ""), "\(duration)"))
                            highlightedText.append(duration)
                        }
                        lines = resultLines
                    }

                    let attributedString = ToWatchFooterTableViewCell.footerText(lines: lines, highlightedText: highlightedText)

                    let content = Content(title: String(format: NSLocalizedString("%@ to watch", comment: ""), "\(ToWatchFooterTableViewCell.counted(movieCount, singular: "movie"))"),
                                          text: attributedString)

                    DispatchQueue.main.async {
                        self.content = content
                        self.applyContent()
                    }
                }.disposed(by: disposeBag)
            }
        }
    }

    private static func pluralized(_ singular: String, count: Int) -> String {
        NSLocalizedString(count == 1 ? singular : "\(singular)s", comment: "")
    }

    private static func counted(_ count: Int, singular: String) -> String {
        "\(count) \(pluralized(singular, count: count))"
    }

    private static func remaining(count: Int, singular: String) -> String {
        switch count {
        case 0:
            return String(format: NSLocalizedString("No %@ remain", comment: ""), "\(pluralized(singular, count: count))")
        case 1:
            return String(format: NSLocalizedString("%@ remains", comment: ""), "\(counted(count, singular: singular))")
        default:
            return String(format: NSLocalizedString("%@ remain", comment: ""), "\(counted(count, singular: singular))")
        }
    }

    private static func joined(_ values: [String]) -> String {
        switch values.count {
        case 0:
            return ""
        case 1:
            return values[0]
        case 2:
            return String(format: NSLocalizedString("%@ and %@", comment: ""), "\(values[0])", "\(values[1])")
        default:
            return String(format: NSLocalizedString("%@, and %@", comment: ""), "\(values.dropLast().joined(separator: ", "))", "\(values.last!)")
        }
    }

    private static func sourceSuffix(_ sourceNames: [String]) -> String {
        guard sourceNames.isEmpty == false else { return "" }
        return String(format: NSLocalizedString(" from your %@ %@", comment: ""), "\(joined(sourceNames))", "\(pluralized("list", count: sourceNames.count))")
    }

    private func applyContent() {
        guard let content = content else { return }
        UIView.performWithoutAnimation {
            title.text = content.title
            label.attributedText = content.text
            invalidateIntrinsicContentSize()
            // The table animates self-sizing changes; laying out here applies the new height without that animation.
            enclosingTableView?.layoutIfNeeded()
        }
    }

    private var enclosingTableView: UITableView? {
        var view = superview
        while let current = view {
            if let tableView = current as? UITableView {
                return tableView
            }
            view = current.superview
        }
        return nil
    }

    private static func footerText(lines: [String], highlightedText: [String]) -> NSAttributedString {
        let attributedString = NSMutableAttributedString(string: lines.joined(separator: "\n"))
        let fullRange = NSRange(location: 0, length: attributedString.length)

        let style = NSMutableParagraphStyle()
        style.paragraphSpacing = 4
        attributedString.addAttribute(.paragraphStyle, value: style, range: fullRange)

        let attributes = [NSAttributedString.Key.foregroundColor: UIColor.label]
        let text = attributedString.string as NSString
        for highlightedString in Set(highlightedText).filter({ $0.isEmpty == false }) {
            var searchRange = fullRange
            while searchRange.length > 0 {
                let range = text.range(of: highlightedString, options: [], range: searchRange)
                guard range.location != NSNotFound else { break }
                attributedString.addAttributes(attributes, range: range)
                let nextLocation = range.location + range.length
                searchRange = NSRange(location: nextLocation, length: fullRange.length - nextLocation)
            }
        }

        return attributedString
    }

    override func awakeFromNib() {
        super.awakeFromNib()

        label.text = nil
        title.text = nil
        emoji.text = nil

        var configuration = UIButton.Configuration.plain()
        configuration.image = UIImage(systemName: "arrow.up.forward")
        // At the cap height's point size the arrow is as tall as the title's capitals.
        let symbolFont = title.font.withSize(title.font.capHeight)
        configuration.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(font: symbolFont)
        configuration.contentInsets = .zero
        linksButton.configuration = configuration
        linksButton.preferredBehavioralStyle = .pad
        linksButton.showsMenuAsPrimaryAction = true
        linksButton.isPointerInteractionEnabled = true
        linksButton.accessibilityLabel = String(localized: "Lists")
        linksButton.accessibilityHint = String(localized: "Shows links to the lists behind To Watch")
        linksButton.addAction(UIAction { _ in
            UISelectionFeedbackGenerator().selectionChanged()
        }, for: .menuActionTriggered)
        linksButton.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(linksButton)
        NSLayoutConstraint.activate([
            // Centers the symbol on the capitals of the title's first line.
            linksButton.centerYAnchor.constraint(equalTo: title.firstBaselineAnchor, constant: -title.font.capHeight / 2),
            // Puts the symbol on the same vertical axis as the menu button of MediaTableViewCell.
            linksButton.centerXAnchor.constraint(equalTo: card.trailingAnchor, constant: -27),
            linksButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 44),
            linksButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            title.trailingAnchor.constraint(lessThanOrEqualTo: linksButton.leadingAnchor)
        ])
    }
}

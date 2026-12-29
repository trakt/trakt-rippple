//
//  MediaHeaderTableViewCell.swift
//  Rippple
//
//  Created by Kevin Cador on 01/08/2025.
//  Copyright © Trakt. All rights reserved.
//

import UIKit

protocol MediaHeaderTableViewCellDelegate: AnyObject {
    func cell(_ cell: MediaHeaderTableViewCell, action: MediaHeaderTableViewCell.Action)
}

final class MediaHeaderTableViewCell: TintedCanvasTableViewCell {
    enum Action {
        case presentEpisodeList
    }

    weak var delegate: MediaHeaderTableViewCellDelegate?

    @IBOutlet var title: UILabel!

    @IBOutlet var copyButton: UIButton!
    @IBOutlet var listButton: UIButton!

    private let translations = MediaTranslations()

    var media: MediaModel! {
        didSet {
            translations.bind(media) { [weak self] in
                self?.updateText()
            }
            updateText()
        }
    }

    private func updateText() {
        var finalMenuElements = [UIAction]()
        switch media! {
        case .movie(let movie):
            var titleElements = [String]()
            titleElements.append(String(localized: "Movie"))
            titleElements.append(translations.title ?? movie.title)
            if let releaseYear = movie.releaseYear {
                titleElements.append("\(releaseYear)")
            }
            title.text = titleElements.joined(separator: " · ")

            listButton.isHidden = true

            if let originalTitle = movie.originalTitle, movie.officialTitle != originalTitle {
                let fullTitle = "\(movie.officialTitle)\((movie.releaseYear != nil) ? " \(movie.releaseYear!)" : "")"
                finalMenuElements.append(UIAction(title: originalTitle,
                                                  handler: { _ in
                                                      UIPasteboard.general.string = originalTitle
                                                  }))
                finalMenuElements.append(UIAction(title: movie.officialTitle,
                                                  handler: { _ in
                                                      UIPasteboard.general.string = movie.officialTitle
                                                  }))
                finalMenuElements.append(UIAction(title: fullTitle,
                                                  handler: { _ in
                                                      UIPasteboard.general.string = fullTitle
                                                  }))
                finalMenuElements.append(UIAction(title: fullTitle.slugify(),
                                                  handler: { _ in
                                                      UIPasteboard.general.string = fullTitle.slugify()
                                                  }))
                finalMenuElements.append(UIAction(title: movie.officialTitle.hashtagify(),
                                                  handler: { _ in
                                                      UIPasteboard.general.string = movie.officialTitle.hashtagify()
                                                  }))
            } else {
                let fullTitle = media!.displayTitle(using: translations)
                finalMenuElements.append(UIAction(title: movie.title,
                                                  handler: { _ in
                                                      UIPasteboard.general.string = movie.title
                                                  }))
                finalMenuElements.append(UIAction(title: fullTitle,
                                                  handler: { _ in
                                                      UIPasteboard.general.string = fullTitle
                                                  }))
                finalMenuElements.append(UIAction(title: fullTitle.slugify(),
                                                  handler: { _ in
                                                      UIPasteboard.general.string = fullTitle.slugify()
                                                  }))
                finalMenuElements.append(UIAction(title: movie.title.hashtagify(),
                                                  handler: { _ in
                                                      UIPasteboard.general.string = movie.title.hashtagify()
                                                  }))
            }
        case .show(let show):
            var titleElements = [String]()
            titleElements.append(String(localized: "Show"))
            titleElements.append(translations.title ?? show.title)
            if let releaseYear = show.releaseYear {
                titleElements.append("\(releaseYear)")
            }
            title.text = titleElements.joined(separator: " · ")

            if let originalTitle = show.originalTitle, show.officialTitle != originalTitle {
                let fullTitle = "\(show.officialTitle)\((show.releaseYear != nil) ? " \(show.releaseYear!)" : "")"
                finalMenuElements.append(UIAction(title: originalTitle,
                                                  handler: { _ in
                                                      UIPasteboard.general.string = originalTitle
                                                  }))
                finalMenuElements.append(UIAction(title: show.officialTitle,
                                                  handler: { _ in
                                                      UIPasteboard.general.string = show.officialTitle
                                                  }))
                finalMenuElements.append(UIAction(title: fullTitle,
                                                  handler: { _ in
                                                      UIPasteboard.general.string = fullTitle
                                                  }))
                finalMenuElements.append(UIAction(title: fullTitle.slugify(),
                                                  handler: { _ in
                                                      UIPasteboard.general.string = fullTitle.slugify()
                                                  }))
                finalMenuElements.append(UIAction(title: show.officialTitle.hashtagify(),
                                                  handler: { _ in
                                                      UIPasteboard.general.string = show.officialTitle.hashtagify()
                                                  }))
            } else {
                let fullTitle = media!.displayTitle(using: translations)
                finalMenuElements.append(UIAction(title: show.title,
                                                  handler: { _ in
                                                      UIPasteboard.general.string = show.title
                                                  }))
                finalMenuElements.append(UIAction(title: fullTitle,
                                                  handler: { _ in
                                                      UIPasteboard.general.string = fullTitle
                                                  }))
                finalMenuElements.append(UIAction(title: fullTitle.slugify(),
                                                  handler: { _ in
                                                      UIPasteboard.general.string = fullTitle.slugify()
                                                  }))
                finalMenuElements.append(UIAction(title: show.title.hashtagify(),
                                                  handler: { _ in
                                                      UIPasteboard.general.string = show.title.hashtagify()
                                                  }))
            }
        case .episode(let episode, let show):
            var titleElements = [String]()
            titleElements.append(String(localized: "Episode"))
            titleElements.append(translations.title ?? show.title)
            titleElements.append(episode.localizedEpisodeNumber)
            title.text = titleElements.joined(separator: " · ")

            let fullTitle = media!.displayTitle(using: translations)
            finalMenuElements.append(UIAction(title: show.title,
                                              handler: { _ in
                                                  UIPasteboard.general.string = show.title
                                              }))
            if let episodeTitle = episode.title {
                finalMenuElements.append(UIAction(title: "\(show.title) \(episodeTitle)",
                                                  handler: { _ in
                                                      UIPasteboard.general.string = "\(show.title) \(episodeTitle)"
                                                  }))
            }
            finalMenuElements.append(UIAction(title: fullTitle,
                                              handler: { _ in
                                                  UIPasteboard.general.string = fullTitle
                                              }))
            finalMenuElements.append(UIAction(title: fullTitle.slugify(),
                                              handler: { _ in
                                                  UIPasteboard.general.string = fullTitle.slugify()
                                              }))
            finalMenuElements.append(UIAction(title: fullTitle.hashtagify(),
                                              handler: { _ in
                                                  UIPasteboard.general.string = fullTitle.hashtagify()
                                              }))
        case .season(let season, let show):
            var titleElements = [String]()
            titleElements.append(String(localized: "Season"))
            titleElements.append(translations.title ?? show.title)
            titleElements.append(translations.seasonTitle ?? season.title ?? "\(season.localizedSeasonNumber)")
            title.text = titleElements.joined(separator: " · ")

            let fullTitle = media!.displayTitle(using: translations)
            if let title = season.title {
                finalMenuElements.append(UIAction(title: "\(show.title) \(title)",
                                                  handler: { _ in
                                                      UIPasteboard.general.string = show.title
                                                  }))
            }
            finalMenuElements.append(UIAction(title: fullTitle,
                                              handler: { _ in
                                                  UIPasteboard.general.string = fullTitle
                                              }))
            finalMenuElements.append(UIAction(title: fullTitle.slugify(),
                                              handler: { _ in
                                                  UIPasteboard.general.string = fullTitle.slugify()
                                              }))
            finalMenuElements.append(UIAction(title: fullTitle.hashtagify(),
                                              handler: { _ in
                                                  UIPasteboard.general.string = fullTitle.hashtagify()
                                              }))
        case .list:
            break
        case .showProgress:
            break
        }

        copyButton.showsMenuAsPrimaryAction = true
        copyButton.menu = UIMenu(title: String(localized: "Copy Text"), options: .displayInline, children: finalMenuElements)
    }

    override func awakeFromNib() {
        super.awakeFromNib()

        title.font = title.font.bold()

        copyButton.tintColor = .secondaryLabel
        listButton.tintColor = .secondaryLabel
        copyButton.preferredBehavioralStyle = .pad
        listButton.preferredBehavioralStyle = .pad
    }

    @IBAction func listButtonTouchedUpInside(_ sender: Any) {
        guard let delegate = delegate else { return }
        delegate.cell(self, action: .presentEpisodeList)
    }
}

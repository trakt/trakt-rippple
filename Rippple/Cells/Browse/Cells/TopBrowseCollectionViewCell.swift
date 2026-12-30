//
//  TopBrowseCollectionViewCell.swift
//  Rippple
//
//  Created by Kevin Cador on 02/07/2023.
//  Copyright © Trakt. All rights reserved.
//

import UIKit

final class TopBrowseCollectionViewCell: UICollectionViewCell {
    @IBOutlet var backdrop: BackdropImageView!
    @IBOutlet var logo: LogoImageView!
    @IBOutlet var rank: UILabel?
    @IBOutlet var label: UILabel?
    @IBOutlet var sublabel: UILabel?

    var notes: String?
    private let translations = MediaTranslations()

    var media: MediaModel! {
        didSet {
            translations.bind(media) { [weak self] in
                self?.label?.text = self?.translations.title ?? self?.media?.movie?.title ?? self?.media?.show?.title
            }
            switch media! {
            case .movie(let movie):
                backdrop.media = media
                logo.media = media
                label?.text = translations.title ?? movie.title
                var info = [String]()
                if let notes = notes {
                    sublabel?.text = notes
                } else {
                    if let genres = movie.genres, !genres.isEmpty {
                        sublabel?.text = genres.map(\.localizedMediaMetadata).joined(separator: ", ")
                    } else if let release = movie.releaseYear {
                        info.append("\(release)")
                        if let status = movie.status, status != "released" {
                            info.append(status.localizedMediaMetadata)
                        }
                        sublabel?.text = info.joined(separator: " · ")
                    }
                }
            case .show(let show), .season(_, let show), .episode(_, let show):
                let media = show.mediaModel
                backdrop.media = media
                logo.media = media
                label?.text = translations.title ?? show.title
                var info = [String]()
                if let airedEpisodes = show.airedEpisodes, airedEpisodes != 0 {
                    info.append(String(format: NSLocalizedString("%@ episode%@", comment: ""), "\(airedEpisodes)", "\(airedEpisodes > 1 ? "s" : "")"))
                } else if let release = show.releaseYear {
                    info.append("\(release)")
                }
                if let status = show.status, status != "returning series" {
                    info.append(status.localizedMediaMetadata)
                }
                if let notes = notes {
                    sublabel?.text = notes
                } else {
                    sublabel?.text = info.joined(separator: " · ")
                }
            case .list, .showProgress:
                fatalError("This type is not handled")
            }
            hideLogoIfBackdropHasText()
        }
    }

    override func awakeFromNib() {
        super.awakeFromNib()

        backdrop.completion = { [weak self] _ in
            guard let self = self else { return }
            self.hideLogoIfBackdropHasText()
        }

        backdrop.addSubview(logo)

        backdrop.layer.cornerRadius = ViewRadius.large.rawValue
        backdrop.layer.cornerCurve = .continuous
        backdrop.layer.masksToBounds = true
        backdrop.backgroundColor = UIColor.tertiarySystemFill
        backdrop.layer.borderWidth = 1
        backdrop.layer.borderColor = UIColor.tertiarySystemFill.cgColor

        logo.clipsToBounds = false
        logo.layer.masksToBounds = false
        logo.layer.shadowColor = UIColor.black.cgColor
        logo.layer.shadowOffset = CGSize(width: 0, height: 0)
        logo.layer.shadowOpacity = 1.0
        logo.layer.shadowRadius = 5.0

        if let rank = rank, let descriptor = UIFontDescriptor.preferredFontDescriptor(withTextStyle: .extraLargeTitle2)
            .withDesign(.rounded) {
            rank.font = UIFont(descriptor: descriptor, size: 48)
        }

        maximumContentSizeCategory = .extraExtraExtraLarge
    }

    /// A backdrop with text on it already shows the title, so a logo on top would write it twice.
    private func hideLogoIfBackdropHasText() {
        logo.isHidden = backdrop.imageLanguage != nil
    }
}

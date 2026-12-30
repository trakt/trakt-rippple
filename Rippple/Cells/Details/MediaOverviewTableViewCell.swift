//
//  MediaOverviewTableViewCell.swift
//  Rippple
//
//  Created by Kevin Cador on 12/01/2019.
//  Copyright © Trakt. All rights reserved.
//

import UIKit

final class MediaOverviewTableViewCell: TintedCanvasTableViewCell {
    @IBOutlet var taglineLabel: UILabel!
    @IBOutlet var overviewLabel: UILabel!
    @IBOutlet var card: CardView!
    @IBOutlet var cardBottomConstraint: NSLayoutConstraint!

    var cardType: CardType = .alone {
        didSet {
            card.cardType = cardType
            cardBottomConstraint.constant = cardType == .top || cardType == .middle ? 0 : 4
        }
    }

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
        switch media! {
        case .movie(let movie):
            if let tagline = translations.tagline ?? movie.tagline, !tagline.isEmpty {
                taglineLabel.text = tagline
                taglineLabel.isHidden = false
            } else {
                taglineLabel.isHidden = true
            }

            if let overview = translations.overview ?? movie.overview, overview.isEmpty == false {
                overviewLabel.text = overview
            } else {
                overviewLabel.text = String(localized: "No Overview.")
            }
        case .show(let show):
            if let tagline = translations.tagline ?? show.tagline, !tagline.isEmpty {
                taglineLabel.text = tagline
                taglineLabel.isHidden = false
            } else {
                taglineLabel.isHidden = true
            }

            if let overview = translations.overview ?? show.overview, overview.isEmpty == false {
                overviewLabel.text = overview
            } else {
                overviewLabel.text = String(localized: "No Overview.")
            }
        case .episode(let episode, _):
            taglineLabel.isHidden = true

            if let overview = translations.overview ?? episode.overview, overview.isEmpty == false {
                overviewLabel.text = overview
            } else {
                overviewLabel.text = String(localized: "No Overview.")
            }
        case .season(let season, _):
            taglineLabel.isHidden = true

            if let overview = translations.overview ?? season.overview, overview.isEmpty == false {
                overviewLabel.text = overview
            } else {
                overviewLabel.text = String(localized: "No Overview.")
            }
        case .list:
            fatalError()
        case .showProgress:
            fatalError()
        }
    }
}

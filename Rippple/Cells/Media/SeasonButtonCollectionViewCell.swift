//
//  SeasonButtonCollectionViewCell.swift
//  Rippple
//
//  Created by Kevin Cador on 21/02/2025.
//  Copyright © Trakt. All rights reserved.
//

import UIKit

final class SeasonButtonCollectionViewCell: UICollectionViewCell {
    @IBOutlet var title: UILabel!
    @IBOutlet var subtitle: UILabel!
    @IBOutlet var meta: CommentCountLabel?
    @IBOutlet var whereToWatchImageView: WhereToWatchImageView?
    @IBOutlet var poster: PosterButton!

    @IBOutlet var cardView: InsideCardView!

    override func awakeFromNib() {
        super.awakeFromNib()

        contentView.autoresizingMask = .flexibleHeight

        poster.layer.cornerRadius = ViewRadius.medium.rawValue
        poster.layer.cornerCurve = .continuous
        poster.layer.masksToBounds = true
        poster.layer.borderWidth = 1
        poster.layer.borderColor = UIColor.tertiarySystemFill.cgColor

        poster.backgroundColor = UIColor.tertiarySystemFill

        title.maximumContentSizeCategory = .extraLarge
        subtitle.maximumContentSizeCategory = .extraLarge
        meta?.maximumContentSizeCategory = .extraLarge
    }

    var media: MediaModel! {
        didSet {
            switch media {
            case .season(let season, let show):
                setupSeason(season: season, show: show)
            default:
                fatalError("Media type not handled in SeasonShowTableViewCell")
            }
        }
    }

    private func setupSeason(season: Season, show: Show) {
        title.text = String(format: NSLocalizedString("Season %@", comment: ""), "\(season.number)")
        if let episodeCount = season.airedEpisodes {
            subtitle.text = String(format: NSLocalizedString("%@ aired", comment: ""), "\(episodeCount)")
        } else {
            subtitle.text = ""
        }

        meta?.media = media

        whereToWatchImageView?.isHidden = true
        // whereToWatchImageView?.media = media

        poster.season = (show, season)
    }
}

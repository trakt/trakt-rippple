//
//  SeasonTableViewCell.swift
//  Rippple
//
//  Created by Kevin Cador on 21/11/2017.
//  Copyright © Trakt. All rights reserved.
//

import UIKit

final class SeasonTableViewCell: TintedCanvasTableViewCell {
    @IBOutlet var seasonTitleLabel: UILabel!
    @IBOutlet var commentsLabel: CommentCountLabel!

    private let translations = MediaTranslations()

    var season: (show: Show, season: Season)! {
        didSet {
            translations.bind(.season(season.season, season.show)) { [weak self] in
                self?.seasonTitleLabel.text = self?.translations.seasonTitle ?? self?.season?.season.title
            }
            seasonTitleLabel.text = translations.seasonTitle ?? season.season.title

            commentsLabel.media = .season(season.season, season.show)
        }
    }
}

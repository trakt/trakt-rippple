//
//  EpisodeTableViewCell.swift
//  Rippple
//
//  Created by Kevin Cador on 21/11/2017.
//  Copyright © Trakt. All rights reserved.
//

import UIKit

final class EpisodeTableViewCell: TintedCanvasTableViewCell {
    @IBOutlet var episodeTitleLabel: UILabel!
    @IBOutlet var commentsLabel: CommentCountLabel!

    var episode: (show: Show, episode: Episode)! {
        didSet {
            episodeTitleLabel.text = String(format: NSLocalizedString("Episode %@", comment: ""), "\(episode.episode.number)")

            commentsLabel.media = .episode(episode.episode, episode.show)
        }
    }
}

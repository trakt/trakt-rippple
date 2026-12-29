//
//  SeasonShowTableViewCell.swift
//  Rippple
//
//  Created by Kevin Cador on 20/10/2020.
//  Copyright © Trakt. All rights reserved.
//

import Foundation
import Receiver
import UIKit

protocol SeasonShowTableViewCellDelegate: AnyObject {
    func cell(_ cell: SeasonShowTableViewCell, action: SeasonShowTableViewCell.Action)
}

final class SeasonShowTableViewCell: TintedCanvasTableViewCell {
    enum Action {
        case actions
    }

    weak var delegate: SeasonShowTableViewCellDelegate?

    @IBOutlet var title: UILabel!
    @IBOutlet var subtitle: UILabel!
    @IBOutlet var meta: CommentCountLabel?
    @IBOutlet var whereToWatchImageView: WhereToWatchImageView?
    @IBOutlet var poster: PosterButton!

    @IBOutlet var card: CardView!

    @IBOutlet var menuButtonContainter: UIView?
    private let menuButtonContextMenu = MediaContextMenuInteractionDelegate()

    private let disposeBag = DisposeBag()

    var progress: SeasonProgress? {
        didSet {
            switch media {
            case .season(let season, let show):
                setupSeason(season: season, show: show)
            default:
                fatalError("Media type not handled in SeasonShowTableViewCell")
            }
        }
    }

    private let translations = MediaTranslations()

    var media: MediaModel! {
        didSet {
            translations.bind(media) { [weak self] in
                self?.title.text = self?.translations.seasonTitle ?? self?.media?.season?.title
            }
            switch media {
            case .season(let season, let show):
                setupSeason(season: season, show: show)
            default:
                fatalError("Media type not handled in SeasonShowTableViewCell")
            }
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        for v in subviews where String(describing: type(of: v)).contains("EditControl") {
            v.removeFromSuperview()
        }
    }

    override func awakeFromNib() {
        super.awakeFromNib()

        contentView.autoresizingMask = .flexibleHeight

        selectionStyle = .none
        let backgroundView = UIView()
        backgroundView.backgroundColor = .clear
        selectedBackgroundView = backgroundView
        let multipleBackgroundView = UIView()
        multipleBackgroundView.backgroundColor = .ripppleTertiaryBackground
        multipleSelectionBackgroundView = multipleBackgroundView

        poster.layer.cornerRadius = ViewRadius.medium.rawValue
        poster.layer.cornerCurve = .continuous
        poster.layer.masksToBounds = true
        poster.layer.borderWidth = 1
        poster.layer.borderColor = UIColor.tertiarySystemFill.cgColor

        poster.backgroundColor = UIColor.tertiarySystemFill
    }

    private func setupSeason(season: Season, show: Show) {
        title.text = translations.seasonTitle ?? season.title
        if let progress = progress, progress.completed > 0 {
            subtitle.text = String(format: NSLocalizedString("%@ aired - %@ watched", comment: ""), "\(progress.aired)", "\(progress.completed)")
        } else if let episodeCount = season.airedEpisodes {
            subtitle.text = String(format: NSLocalizedString("%@ aired", comment: ""), "\(episodeCount)")
        } else {
            subtitle.text = ""
        }

        menuButtonContextMenu.media = media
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

            menuButton.addAction(UIAction { [weak self] _ in
                guard let self = self else { return }
                menuButton.menu = self.menuButtonContextMenu.menu
                UISelectionFeedbackGenerator().selectionChanged()
                menuButton.imageView?.addSymbolEffect(.bounce.down.byLayer, options: .speed(1.3))
            }, for: .menuActionTriggered)
        }

        meta?.media = media

        whereToWatchImageView?.isHidden = true
        whereToWatchImageView?.media = media

        poster.season = (show, season)
    }

    @IBAction func moreAction(_ sender: Any) {
        guard let delegate = delegate else { return }
        delegate.cell(self, action: .actions)
    }
}

//
//  NotesTableViewCell.swift
//  Rippple
//
//  Created by Kevin Cador on 27/09/2023.
//  Copyright © Trakt. All rights reserved.
//

import Foundation
import Receiver
import UIKit

protocol NotesTableViewCellDelegate: AnyObject {
    func cell(_ cell: NotesTableViewCell, action: NotesTableViewCell.Action)
}

final class NotesTableViewCell: TintedCanvasTableViewCell {
    enum Action {
        case media(MediaModel)
        case person(Person)
    }

    weak var delegate: NotesTableViewCellDelegate?

    @IBOutlet var metadata: UILabel!
    @IBOutlet var notes: NotesLabel!

    @IBOutlet var contentPoster: PosterImageView!
    @IBOutlet var contentShot: PeopleProfileImageView!
    @IBOutlet var contentTitle: UILabel!
    @IBOutlet var contentSubtitle: UILabel!

    private let disposeBag = DisposeBag()

    var noteItem: NoteItem! {
        didSet {
            notes.noteItem = noteItem
            switch noteItem.noteAttachement.type {
            case .movie:
                metadata.text = String(localized: "Movie Notes")
                media = MediaModel(item: noteItem)
            case .show:
                metadata.text = String(localized: "Show Notes")
                media = MediaModel(item: noteItem)
            case .season:
                metadata.text = String(localized: "Season Notes")
                media = MediaModel(item: noteItem)
            case .episode:
                metadata.text = String(localized: "Episode Notes")
                media = MediaModel(item: noteItem)
            case .person:
                metadata.text = String(localized: "People Notes")
                person = noteItem.person!
            case .history:
                metadata.text = String(localized: "History Notes")
                media = MediaModel(item: noteItem)
            case .collection:
                metadata.text = String(localized: "Library Notes")
                media = MediaModel(item: noteItem)
            case .rating:
                let media = MediaModel(item: noteItem)
                if let userRating = media?.userRating {
                    metadata.text = String(format: NSLocalizedString("Rating Notes - %@/10", comment: ""), "\(userRating)")
                } else {
                    metadata.text = String(localized: "Rating Notes")
                }
                self.media = media
            case .unknown:
                metadata.text = String(localized: "Unknown Notes")
            }
            switch noteItem.note.privacy {
            case .all:
                metadata.text = metadata.text! + String(localized: " - Public")
            case .friends:
                metadata.text = metadata.text! + String(localized: " - Friends")
            case .me:
                metadata.text = metadata.text! + String(localized: " - Private")
            case .unknown:
                metadata.text = metadata.text!
            }
            if noteItem.note.spoiler {
                metadata.text = metadata.text! + String(localized: " - Spoiler Alert!")
            }
        }
    }

    private var person: Person? {
        didSet {
            guard let person = person else { return }
            contentShot.person = person
            contentTitle.text = person.name
            contentSubtitle.text = ""
            contentShot.isHidden = false
        }
    }

    private let translations = MediaTranslations()

    private var media: MediaModel? {
        didSet {
            translations.bind(media) { [weak self] in
                self?.contentTitle.text = self?.translations.title ?? self?.media?.movie?.title ?? self?.media?.show?.title
            }
            switch media {
            case .movie(let movie):
                contentTitle.text = translations.title ?? movie.title
                var info = [String]()
                if let release = movie.releaseYear {
                    info.append("\(release)")
                }
                if let status = movie.status, status != "released" {
                    info.append(status.localizedMediaMetadata)
                }
                contentSubtitle.text = info.joined(separator: " · ")

                contentPoster.movie = movie
            case .show(let show):
                contentTitle.text = translations.title ?? show.title
                var info = [String]()
                if let airedEpisodes = show.airedEpisodes, airedEpisodes != 0 {
                    info.append(String(format: NSLocalizedString("%@ episode%@", comment: ""), "\(airedEpisodes)", "\(airedEpisodes > 1 ? "s" : "")"))
                } else if let release = show.releaseYear {
                    info.append("\(release)")
                }
                if let status = show.status, status != "returning series" {
                    info.append(status.localizedMediaMetadata)
                }
                contentSubtitle.text = info.joined(separator: " · ")

                contentPoster.show = show
            case .episode(let episode, let show):
                contentTitle.text = translations.title ?? show.title
                contentSubtitle.text = episode.localizedEpisodeNumber

                contentPoster.show = show
            case .season(let season, let show):
                contentTitle.text = translations.title ?? show.title
                if let seasonTitle = translations.seasonTitle ?? season.title {
                    contentSubtitle.text = seasonTitle
                } else if season.number > 0 {
                    contentSubtitle.text = String(format: NSLocalizedString("Season %@", comment: ""), "\(season.number)")
                } else {
                    contentSubtitle.text = String(localized: "A Season")
                }

                contentPoster.show = show
            case .list:
                fatalError()
            case .showProgress:
                fatalError()
            case nil:
                fatalError()
            }
            contentShot.isHidden = true
        }
    }

    override func awakeFromNib() {
        super.awakeFromNib()

        contentPoster.layer.cornerRadius = contentPoster.bounds.size.height / 2.0
        contentPoster.layer.cornerCurve = .circular
        contentPoster.layer.masksToBounds = true
        contentPoster.layer.borderWidth = 1
        contentPoster.layer.borderColor = UIColor.tertiarySystemFill.cgColor

        contentShot.layer.cornerRadius = contentShot.bounds.size.height / 2.0
        contentShot.layer.cornerCurve = .circular
        contentShot.layer.masksToBounds = true
        contentShot.layer.borderWidth = 1
        contentShot.layer.borderColor = UIColor.tertiarySystemFill.cgColor
    }

    @IBAction func mediaAreaTouched(_ sender: Any) {
        guard let delegate = delegate else { return }
        if let media = media {
            delegate.cell(self, action: .media(media))
        } else if let person = person {
            delegate.cell(self, action: .person(person))
        }
    }
}

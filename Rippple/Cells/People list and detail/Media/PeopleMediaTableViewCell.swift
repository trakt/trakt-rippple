//
//  PeopleMediaTableViewCell.swift
//  Rippple
//
//  Created by Kevin Cador on 21/09/2019.
//  Copyright © Trakt. All rights reserved.
//

import Receiver
import UIKit

protocol PeopleMediaTableViewCellDelegate: AnyObject {
    func cell(_ cell: PeopleMediaTableViewCell, action: PeopleMediaTableViewCell.Action)
}

final class PeopleMediaTableViewCell: TintedCanvasTableViewCell {
    enum Action {
//        case showAll
        case showCast(Cast)
        case showCrew(Job)
        case showMedia(MediaItem)
        case showEpisodes(Show)
    }

    weak var delegate: PeopleMediaTableViewCellDelegate?

    @IBOutlet var collectionView: UICollectionView!
    @IBOutlet var title: UILabel!

    @IBOutlet var moreButton: UIButton!

    private let contextMenu = ContextMenuHelper()

    private let disposeBag = DisposeBag()

    static var captionedHeight: CGFloat {
        height(forRailHeight: MediaCollectionViewCell.captionedSize.height)
    }

    static var posterOnlyHeight: CGFloat {
        height(forRailHeight: MediaCollectionViewCell.posterOnlySize.height)
    }

    /// Card insets (4 + 4), title top (10), title to rail (8) and rail to card bottom (8), as in the XIB.
    private static func height(forRailHeight railHeight: CGFloat) -> CGFloat {
        (34 + UIFont.preferredFont(forTextStyle: .headline).lineHeight + railHeight).rounded(.up)
    }

    var isRecentlyWatched = false
    var watchedEpisodes = [Int64: WatchedEpisodesWithPerson]()
    var personName: String?
    var loadOnlyEpisode: ((Show) async -> Episode?)?

    var casts: [Cast]? {
        didSet {
            collectionView.reloadData()
        }
    }

    var crews: [Job]? {
        didSet {
            collectionView.reloadData()
        }
    }

    var knownFor: [MediaItem]? {
        didSet {
            collectionView.reloadData()
        }
    }

    override func awakeFromNib() {
        super.awakeFromNib()

        collectionView.allowsFocus = false
        collectionView.dragDelegate = self

        collectionView.dragInteractionEnabled = UserDefaults.standard.bool(forKey: "GeneralSettings.dragging")

        dragEnabledReceiver.listen { [weak self] _ in
            guard let self = self else { return }
            self.collectionView.dragInteractionEnabled = UserDefaults.standard.bool(forKey: "GeneralSettings.dragging")
        }.disposed(by: disposeBag)
    }

    override func prepareForReuse() {
        super.prepareForReuse()

        collectionView.scrollRectToVisible(CGRect(x: 0, y: 0, width: 1, height: 1), animated: false)
    }

//    @IBAction func showAll(_ sender: Any) {
//        guard let delegate = delegate else { return }
//        delegate.cell(self, action: .showAll)
//    }
}

extension PeopleMediaTableViewCell: UICollectionViewDelegateFlowLayout {
    func collectionView(_ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout, sizeForItemAt indexPath: IndexPath) -> CGSize {
        knownFor == nil ? MediaCollectionViewCell.captionedSize : MediaCollectionViewCell.posterOnlySize
    }
}

extension PeopleMediaTableViewCell: UICollectionViewDelegate {
    func collectionView(_ collectionView: UICollectionView, contextMenuConfigurationForItemAt indexPath: IndexPath, point: CGPoint) -> UIContextMenuConfiguration? {
        let cell = collectionView.cellForItem(at: indexPath) as? MediaCollectionViewCell
        contextMenu.cell = cell
        contextMenu.controller = (delegate as! UIViewController)

        return UIContextMenuConfiguration(identifier: nil, previewProvider: {
            self.contextMenu.previewViewController
        }, actionProvider: { _ in
            let menu = self.contextMenu.menu
            guard let episodesAction = self.episodesAction(at: indexPath) else { return menu }
            return menu.replacingChildren([UIMenu(options: .displayInline, children: [episodesAction])] + menu.children)
        })
    }

    private func episodesAction(at indexPath: IndexPath) -> UIAction? {
        guard let casts = casts, casts.indices.contains(indexPath.row) else { return nil }
        let cast = casts[indexPath.row]
        guard let show = cast.show, let episodeCount = cast.episodeCount, episodeCount > 0, let personName = personName else { return nil }

        return UIAction(title: "Episodes with \(personName)", image: UIImage(systemName: "list.and.film")) { [weak self] _ in
            guard let self = self else { return }
            self.delegate?.cell(self, action: .showEpisodes(show))
        }
    }

    func collectionView(_ collectionView: UICollectionView, previewForHighlightingContextMenuWithConfiguration configuration: UIContextMenuConfiguration) -> UITargetedPreview? {
        guard let poster = contextMenu.previewView else { return nil }
        return UITargetedPreview(view: poster, parameters: UIPreviewParameters())
    }

    func collectionView(_ collectionView: UICollectionView, previewForDismissingContextMenuWithConfiguration configuration: UIContextMenuConfiguration) -> UITargetedPreview? {
        guard let poster = contextMenu.previewView else { return nil }
        return UITargetedPreview(view: poster, parameters: UIPreviewParameters())
    }

    func collectionView(_ collectionView: UICollectionView, willPerformPreviewActionForMenuWith configuration: UIContextMenuConfiguration, animator: UIContextMenuInteractionCommitAnimating) {
        guard let controller = contextMenu.commitViewController else { return }
        (delegate as! UIViewController).navigationController?.show(controller, sender: self)
    }
}

extension PeopleMediaTableViewCell: UICollectionViewDataSource {
    func numberOfSections(in collectionView: UICollectionView) -> Int {
        return 1
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        collectionView.register(UINib(nibName: "MediaCollectionViewCell", bundle: nil), forCellWithReuseIdentifier: "media")

        if let casts = casts {
            return casts.count
        } else if let crews = crews {
            return crews.count
        } else if let knownFor = knownFor {
            return knownFor.count
        }

        return 0
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "media", for: indexPath) as! MediaCollectionViewCell
        if let casts = casts {
            cell.isRecentlyWatched = isRecentlyWatched
            cell.watchedEpisodes = casts[indexPath.row].show?.identifiers.trakt.flatMap { watchedEpisodes[$0] }
            cell.loadOnlyEpisode = loadOnlyEpisode
            cell.cast = casts[indexPath.row]
        } else if let crews = crews {
            cell.crew = crews[indexPath.row]
        } else if let knownFor = knownFor {
            cell.mediaItem = knownFor[indexPath.row]
        }
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard let delegate = delegate else { return }

        if let casts = casts {
            delegate.cell(self, action: .showCast(casts[indexPath.row]))
        } else if let crews = crews {
            delegate.cell(self, action: .showCrew(crews[indexPath.row]))
        } else if let knownFor = knownFor {
            delegate.cell(self, action: .showMedia(knownFor[indexPath.row]))
        }
    }
}

extension PeopleMediaTableViewCell: UICollectionViewDragDelegate {
    func collectionView(_ collectionView: UICollectionView, itemsForBeginning session: UIDragSession, at indexPath: IndexPath) -> [UIDragItem] {
        return UIDragItem.mediaItems(from: collectionView.cellForItem(at: indexPath) as? MediaDragSource)
    }

    func collectionView(_ collectionView: UICollectionView, itemsForAddingTo session: UIDragSession, at indexPath: IndexPath, point: CGPoint) -> [UIDragItem] {
        return UIDragItem.mediaItems(from: collectionView.cellForItem(at: indexPath) as? MediaDragSource)
    }

    func collectionView(_ collectionView: UICollectionView, dragPreviewParametersForItemAt indexPath: IndexPath) -> UIDragPreviewParameters? {
        guard let cell = collectionView.cellForItem(at: indexPath), let source = cell as? MediaDragSource else { return nil }
        return UIDragItem.dragPreviewParameters(from: source.dragPreviewView, in: cell)
    }
}

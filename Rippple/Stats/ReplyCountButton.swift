//
//  ReplyCountButton.swift
//  Rippple
//
//  Created by Kevin Cador on 20/07/2025.
//  Copyright © Trakt. All rights reserved.
//

import Moya
import Receiver
import UIKit

final class ReplyCountButton: UIButton {
    /// Comments whose payload count is stale after a reply was posted here. Main thread only.
    private static var changedCommentIds = Set<Int64>()

    private let disposeBag = DisposeBag()

    override func awakeFromNib() {
        super.awakeFromNib()

        commentPostedReceiver.listen { [weak self] commentModel in
            // Comments are posted from background network callbacks
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }

                if let media = self.media,
                   media == commentModel.media {
                    self.update(with: media)
                }

                let postedComment = commentModel.comment
                if postedComment.parentIdentifier != 0 {
                    ReplyCountButton.changedCommentIds.insert(postedComment.parentIdentifier)
                }

                if let comment = self.comment,
                   comment == postedComment || comment.identifier == postedComment.parentIdentifier {
                    self.cancellable = self.fetchCommentCount(type: .comment(commentId: comment.identifier))
                }
            }
        }.disposed(by: disposeBag)
    }

    private var cancellable: Cancellable? {
        willSet {
            cancelCancellable()
        }
    }

    deinit {
        cancelCancellable()
        print("deiniting ReplyCountButton")
    }

    var comment: Comment? {
        willSet {
            cancelCancellable()
        }
        didSet {
            guard let comment = comment else { return }
            commentCount = comment.replies
            if ReplyCountButton.changedCommentIds.contains(comment.identifier) {
                cancellable = fetchCommentCount(type: .comment(commentId: comment.identifier))
            }
        }
    }

    var media: MediaModel? {
        didSet {
            if media == oldValue { return }
            update(with: media)
        }
    }

    private func update(with media: MediaModel?) {
        guard let media = media else { return }
        switch media {
        case .movie(let movie):
            commentCount = movie.commentCount
            cancellable = fetchCommentCount(type: .movie(movieId: movie.identifiers.trakt!))
        case .show(let show):
            commentCount = show.commentCount
            cancellable = fetchCommentCount(type: .show(showId: show.identifiers.trakt!))
        case .episode(let episode, let show):
            commentCount = episode.commentCount
            cancellable = fetchCommentCount(type: .episode(showId: show.identifiers.trakt!,
                                                           season: episode.season,
                                                           episode: episode.number))
        case .season(let season, let show):
            commentCount = season.commentCount
            cancellable = fetchCommentCount(type: .season(showId: show.identifiers.trakt!,
                                                          season: season.number))
        case .list:
            fatalError()
        case .showProgress:
            fatalError()
        }
    }

    private var commentCount: Int? {
        didSet {
            guard var configuration = configuration else {
                fatalError()
            }
            var container = AttributeContainer()
            container.font = .caption
            if let commentCount = commentCount {
                configuration.attributedTitle = AttributedString("\(commentCount)",
                                                                 attributes: container)
            } else {
                configuration.attributedTitle = AttributedString("0",
                                                                 attributes: container)
            }
            configuration.image = UIImage(systemName: "arrowshape.turn.up.left")
            configuration.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(textStyle: .caption1)
            configuration.imagePadding = 4.0
            configuration.buttonSize = .mini
            self.configuration = configuration
            superview?.setNeedsLayout()
            superview?.layoutIfNeeded()
        }
    }

    private func cancelCancellable() {
        if let cancellable = cancellable {
            cancellable.cancel()
        }
    }

    private func fetchCommentCount(type: TraktObjectType) -> Cancellable {
        let requestedCommentId = comment?.identifier
        let requestedMedia = media
        return TraktAPIProvider.provider.request(.commentCount(type: type), callbackQueue: DispatchQueue.global(qos: .utility)) { [weak self] result in
            switch result {
            case .success(let moyaResponse):
                do {
                    let response = try moyaResponse.filterSuccessfulStatusCodes()

                    if let response = response.response {
                        let allHTTPHeaders = response.allHeaderFields
                        if let itemCount = allHTTPHeaders["x-pagination-item-count"] as? String {
                            DispatchQueue.main.async { [weak self] in
                                guard let self = self,
                                      self.comment?.identifier == requestedCommentId,
                                      self.media == requestedMedia else { return }
                                self.commentCount = Int(itemCount)
                            }
                        }
                    }
                } catch {
                    print("Stats request JSON mapping failed! \(error)")
                }
            case .failure(let error):
                if error.localizedDescription == "cancelled" { return }
                print("Stats request failure \(error)")
            }
        }
    }
}

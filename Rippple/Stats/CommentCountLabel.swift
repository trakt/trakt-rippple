//
//  CommentCountLabel.swift
//  Rippple
//
//  Created by Kevin Cador on 07/12/2017.
//  Copyright © Trakt. All rights reserved.
//

import Moya
import Receiver
import UIKit

final class CommentCountLabel: UILabel {
    private let disposeBag = DisposeBag()

    enum Mode: Int {
        case text
        case alone
    }

    var mode: Mode = .text

    override func awakeFromNib() {
        super.awakeFromNib()

        commentPostedReceiver.listen { [weak self] commentModel in
            // Comments are posted from background network callbacks
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }

                if let media = self.media,
                   media == commentModel.media {
                    self.update(with: media)
                    // Reactions mode shows no count, and the request would cancel the summary fetch.
                    if self.mode == .alone || UserDefaults.standard.integer(forKey: "GeneralSettings.commentscount") != 4 {
                        self.cancellable = self.fetchCommentCount(for: media)
                    }
                }

                if let comment = self.comment,
                   comment == commentModel.comment {
                    self.cancellable = self.fetchCommentCount(type: .comment(commentId: comment.identifier))
                }
            }
        }.disposed(by: disposeBag)

        onMediaReactionsChangedReceiver.listen { [weak self] target in
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                guard self.mode == .text,
                      UserDefaults.standard.integer(forKey: "GeneralSettings.commentscount") == 4,
                      let media = self.media,
                      MediaReactionsTarget(media: media) == target else { return }
                self.renderReactions(MediaReactionsManager.shared.summary(for: target))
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
        print("deiniting CommentCountLabel")
    }

    var comment: Comment? {
        willSet {
            cancelCancellable()
        }
        didSet {
            guard let comment = comment else { return }
            commentCount = comment.replies
            cancellable = fetchCommentCount(type: .comment(commentId: comment.identifier))
        }
    }

    var media: MediaModel? {
        willSet {
            if newValue != media {
                cancelCancellable()
            }
        }
        didSet {
            // Same media can arrive again with its full data, so a new rating or count still re-renders.
            if media == oldValue,
               media?.rating == oldValue?.rating,
               CommentCountLabel.payloadCommentCount(of: media) == CommentCountLabel.payloadCommentCount(of: oldValue) { return }
            update(with: media)
        }
    }

    private func update(with media: MediaModel?) {
        guard let media = media else { return }

        let symbolStyle = UIImage.SymbolConfiguration(font: font, scale: .small)

        let heartTextAttachment = NSTextAttachment()
        heartTextAttachment.image = UIImage(systemName: "heart.fill")?.withConfiguration(symbolStyle).withTintColor(.tertiaryLabel)

        switch mode {
        case .alone:
            break
        case .text:
            if UserDefaults.standard.integer(forKey: "GeneralSettings.commentscount") == 3 {
                // do nothing, continue to get commments count
            } else if UserDefaults.standard.integer(forKey: "GeneralSettings.commentscount") == 0 {
                // do nothing, continue to get commments count
            } else if UserDefaults.standard.integer(forKey: "GeneralSettings.commentscount") == 1 {
                if let rating = media.rating {
                    let fullString = NSMutableAttributedString(string: "")
                    fullString.append(NSAttributedString(attachment: heartTextAttachment))
                    fullString.append(NSAttributedString(string: "\(Int(round(rating * 10.0)))%"))
                    attributedText = fullString
                    return
                }
            } else if UserDefaults.standard.integer(forKey: "GeneralSettings.commentscount") == 4 {
                updateReactions(with: media)
                return
            } else {
                attributedText = NSMutableAttributedString(string: "")
                return
            }
        }

        commentCount = CommentCountLabel.payloadCommentCount(of: media)
        if commentCount == nil {
            cancellable = fetchCommentCount(for: media)
        }
    }

    private static func payloadCommentCount(of media: MediaModel?) -> Int? {
        switch media {
        case .movie(let movie):
            return movie.commentCount
        case .show(let show):
            return show.commentCount
        case .episode(let episode, _):
            return episode.commentCount
        case .season(let season, _):
            return season.commentCount
        case .list, .showProgress, nil:
            return nil
        }
    }

    /// The count in the media payload doesn't include a comment just posted.
    private func fetchCommentCount(for media: MediaModel) -> Cancellable? {
        switch media {
        case .movie(let movie):
            return fetchCommentCount(type: .movie(movieId: movie.identifiers.trakt!))
        case .show(let show):
            return fetchCommentCount(type: .show(showId: show.identifiers.trakt!))
        case .episode(let episode, let show):
            return fetchCommentCount(type: .episode(showId: show.identifiers.trakt!,
                                                    season: episode.season,
                                                    episode: episode.number))
        case .season(let season, let show):
            return fetchCommentCount(type: .season(showId: show.identifiers.trakt!,
                                                   season: season.number))
        case .list, .showProgress:
            return nil
        }
    }

    private var commentCount: Int? {
        didSet {
            switch mode {
            case .alone:
                if let commentCount = commentCount {
                    text = "\(commentCount)"
                } else {
                    text = "0"
                }
            case .text:
                let symbolStyle = UIImage.SymbolConfiguration(font: font, scale: .small)

                let heartTextAttachment = NSTextAttachment()
                heartTextAttachment.image = UIImage(systemName: "heart.fill")?.withConfiguration(symbolStyle).withTintColor(.tertiaryLabel)

                let fullString = NSMutableAttributedString(string: "")

                if let media = media {
                    if UserDefaults.standard.integer(forKey: "GeneralSettings.commentscount") == 3 {
                        if let rating = media.rating {
                            fullString.append(NSAttributedString(attachment: heartTextAttachment))
                            fullString.append(NSAttributedString(string: "\(Int(round(rating * 10.0)))% "))
                        }
                        // continue to get commments count
                    } else if UserDefaults.standard.integer(forKey: "GeneralSettings.commentscount") == 0 {
                        // do nothing, continue to get commments count
                    } else if UserDefaults.standard.integer(forKey: "GeneralSettings.commentscount") == 1 {
                        if let rating = media.rating {
                            fullString.append(NSAttributedString(attachment: heartTextAttachment))
                            fullString.append(NSAttributedString(string: "\(Int(round(rating * 10.0)))%"))
                            attributedText = fullString
                            return
                        }
                    } else if UserDefaults.standard.integer(forKey: "GeneralSettings.commentscount") == 4 {
                        // Reactions are rendered by updateReactions(with:), a late comment count must not overwrite them
                        return
                    } else {
                        attributedText = NSMutableAttributedString(string: "")
                        return
                    }
                }

                let commentTextAttachment = NSTextAttachment()
                if comment != nil {
                    commentTextAttachment.image = UIImage(systemName: "arrowshape.turn.up.left")?.withConfiguration(symbolStyle).withTintColor(.tertiaryLabel)
                } else {
                    commentTextAttachment.image = UIImage(systemName: "bubble.fill")?.withConfiguration(symbolStyle).withTintColor(.tertiaryLabel)
                }
                fullString.append(NSAttributedString(attachment: commentTextAttachment))

                if let commentCount = commentCount {
                    fullString.append(NSAttributedString(string: "\(commentCount)"))
                } else {
                    fullString.append(NSAttributedString(string: "0"))
                }
                attributedText = fullString
            }
        }
    }

    private func updateReactions(with media: MediaModel) {
        guard let target = MediaReactionsTarget(media: media) else {
            text = nil
            return
        }
        renderReactions(MediaReactionsManager.shared.summary(for: target))

        let requestedMedia = media
        cancellable = MediaReactionsManager.shared.fetchListSummary(for: target) { [weak self] summary in
            guard let self = self, self.media == requestedMedia, let summary = summary else { return }
            self.renderReactions(summary)
        }
    }

    private func renderReactions(_ summary: MediaReactionsSummary?) {
        text = summary?.topReactions(using: MediaReactionsManager.shared.possibleReactions).map { $0.emoji }.joined()
    }

    private func cancelCancellable() {
        if let cancellable = cancellable {
            cancellable.cancel()
        }
    }

    private func fetchCommentCount(type: TraktObjectType) -> Cancellable {
        let requestedMedia = media
        let requestedComment = comment
        return TraktAPIProvider.provider.request(.commentCount(type: type), callbackQueue: DispatchQueue.global(qos: .utility)) { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .success(let moyaResponse):
                do {
                    let response = try moyaResponse.filterSuccessfulStatusCodes()

                    if let response = response.response {
                        let allHTTPHeaders = response.allHeaderFields
                        if let itemCount = allHTTPHeaders["x-pagination-item-count"] as? String {
                            DispatchQueue.main.async { [weak self] in
                                guard let self = self, self.media == requestedMedia, self.comment == requestedComment else { return }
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

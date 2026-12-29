//
//  CommentPreviewView.swift
//  NotificationContent
//
//  Created by Kevin Cador on 16/12/2026.
//  Copyright © Trakt. All rights reserved.
//

import UIKit

/// What the comment is about, the comment it answers, then the comment itself.
final class CommentPreviewView: UIView {
    private let stackView = UIStackView()
    private var commentViews = [CommentPreviewCommentView]()

    override init(frame: CGRect) {
        super.init(frame: frame)

        stackView.axis = .vertical
        stackView.spacing = 14
        stackView.isLayoutMarginsRelativeArrangement = true
        stackView.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 0, leading: 16, bottom: 16, trailing: 16)
        stackView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stackView)
        NSLayoutConstraint.activate([
            stackView.topAnchor.constraint(equalTo: topAnchor),
            stackView.leadingAnchor.constraint(equalTo: leadingAnchor),
            stackView.trailingAnchor.constraint(equalTo: trailingAnchor),
            stackView.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func show(_ preview: CommentPreview, kind: CommentNotification.Kind) {
        stackView.arrangedSubviews.forEach { $0.removeFromSuperview() }
        commentViews = []

        if let media = preview.media {
            stackView.addArrangedSubview(CommentPreviewMediaView(media: media))
        }
        // A reply answers the user's comment and a reaction is to it, so those are theirs.
        if let parent = preview.parent {
            let parentView = CommentPreviewCommentView(comment: parent, role: .parent, isOwn: kind == .reply, showsReactions: false)
            stackView.addArrangedSubview(parentView)
            stackView.setCustomSpacing(6, after: parentView)
            commentViews.append(parentView)
        }
        let commentView = CommentPreviewCommentView(comment: preview.comment, role: .main, isOwn: kind == .reaction, showsReactions: kind == .reaction)
        stackView.addArrangedSubview(commentView)
        commentViews.append(commentView)
    }

    /// False when there is no hidden spoiler at `point`.
    func revealSpoilers(at point: CGPoint) -> Bool {
        return commentViews.contains { $0.revealSpoilers(at: convert(point, to: $0)) }
    }
}

// MARK: - Media

private final class CommentPreviewMediaView: UIStackView {
    init(media: CommentPreview.Media) {
        super.init(frame: .zero)

        axis = .vertical
        spacing = 1
        isLayoutMarginsRelativeArrangement = true
        directionalLayoutMargins = NSDirectionalEdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12)
        backgroundColor = .tertiarySystemFill
        layer.cornerRadius = 12
        layer.cornerCurve = .continuous

        let titleLabel = UILabel()
        titleLabel.font = UIFontMetrics(forTextStyle: .subheadline).scaledFont(for: .systemFont(ofSize: 15, weight: .semibold))
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.text = media.title
        addArrangedSubview(titleLabel)

        let subtitleLabel = UILabel()
        subtitleLabel.font = .preferredFont(forTextStyle: .footnote)
        subtitleLabel.adjustsFontForContentSizeCategory = true
        subtitleLabel.textColor = .secondaryLabel
        subtitleLabel.text = media.subtitle
        addArrangedSubview(subtitleLabel)
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

// MARK: - Comment

private final class CommentPreviewCommentView: UIStackView {
    enum Role {
        /// The comment that is answered: dimmed and cut short, with the line that ties it to its answer.
        case parent
        case main
    }

    private static let dateFormatter = RelativeDateTimeFormatter()

    private let comment: CommentPreview.Comment
    private let role: Role
    private let bodyLabel = UILabel()
    private let avatarView = UIImageView(image: UIImage(systemName: "person.crop.circle.fill"))
    private var gifView: CommentPreviewGIFView?
    private var hidesSpoilers = false

    private var bodyFont: UIFont {
        return .preferredFont(forTextStyle: role == .parent ? .subheadline : .body)
    }

    private var bodyColor: UIColor {
        return role == .parent ? .secondaryLabel : .label
    }

    init(comment: CommentPreview.Comment, role: Role, isOwn: Bool, showsReactions: Bool) {
        self.comment = comment
        self.role = role
        super.init(frame: .zero)

        spacing = 10
        alignment = .fill
        addArrangedSubview(avatarColumn())

        let contentStackView = UIStackView(arrangedSubviews: [bylineLabel(isOwn: isOwn), bodyLabel])
        contentStackView.axis = .vertical
        contentStackView.spacing = 3
        addArrangedSubview(contentStackView)

        bodyLabel.adjustsFontForContentSizeCategory = true
        showBody(revealsSpoilers: isOwn)
        hidesSpoilers = isOwn == false && (comment.containsSpoiler || bodyHidesText)

        if let gifURL = comment.gif.flatMap({ URL(string: $0.url) }) {
            let gifView = CommentPreviewGIFView(url: gifURL, isBlurred: isOwn == false && comment.containsSpoiler)
            contentStackView.setCustomSpacing(8, after: bodyLabel)
            contentStackView.addArrangedSubview(CommentPreviewCommentView.leadingAligned(gifView))
            self.gifView = gifView
        }
        if showsReactions, let reactions = comment.reactions, reactions.reactionCount >= 1 {
            contentStackView.setCustomSpacing(8, after: contentStackView.arrangedSubviews.last ?? bodyLabel)
            contentStackView.addArrangedSubview(CommentPreviewCommentView.leadingAligned(CommentPreviewCommentView.reactionsView(reactions)))
        }

        loadAvatar()
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func revealSpoilers(at point: CGPoint) -> Bool {
        let isOnBody = bodyLabel.bounds.contains(convert(point, to: bodyLabel))
        let isOnGIF = gifView.map { $0.bounds.contains(convert(point, to: $0)) } ?? false
        guard hidesSpoilers, isOnBody || isOnGIF else { return false }

        hidesSpoilers = false
        showBody(revealsSpoilers: true)
        gifView?.isBlurred = false
        return true
    }

    private var bodyHidesText: Bool {
        guard let attributedText = bodyLabel.attributedText else { return false }
        var hidesText = false
        attributedText.enumerateAttribute(MarkdownSpoiler.hiddenAttribute, in: NSRange(location: 0, length: attributedText.length)) { value, _, stop in
            guard value != nil else { return }
            hidesText = true
            stop.pointee = true
        }
        return hidesText
    }

    private func showBody(revealsSpoilers: Bool) {
        bodyLabel.attributedText = comment.attributedBody(font: bodyFont, color: bodyColor, revealsSpoilers: revealsSpoilers)
        // The preview is a glimpse; the whole comment is a tap away. Set after the text, whose paragraph style would win.
        bodyLabel.numberOfLines = role == .parent ? 4 : 10
        bodyLabel.lineBreakMode = .byTruncatingTail
    }

    private func avatarColumn() -> UIView {
        let avatarSize: CGFloat = 26
        avatarView.tintColor = .tertiaryLabel
        avatarView.contentMode = .scaleAspectFill
        avatarView.clipsToBounds = true
        avatarView.layer.cornerRadius = avatarSize / 2
        avatarView.layer.borderWidth = 1
        updateAvatarBorder()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: CommentPreviewCommentView, _: UITraitCollection) in
            view.updateAvatarBorder()
        }

        let threadLine = UIView()
        threadLine.backgroundColor = role == .parent ? .quaternaryLabel : .clear
        threadLine.layer.cornerRadius = 1

        let column = UIStackView(arrangedSubviews: [avatarView, threadLine])
        column.axis = .vertical
        column.alignment = .center
        column.spacing = 4
        NSLayoutConstraint.activate([
            column.widthAnchor.constraint(equalToConstant: avatarSize),
            avatarView.widthAnchor.constraint(equalToConstant: avatarSize),
            avatarView.heightAnchor.constraint(equalToConstant: avatarSize),
            threadLine.widthAnchor.constraint(equalToConstant: 2)
        ])
        return column
    }

    /// A layer's color does not follow the appearance by itself.
    private func updateAvatarBorder() {
        avatarView.layer.borderColor = UIColor.tertiarySystemFill.resolvedColor(with: traitCollection).cgColor
    }

    private func bylineLabel(isOwn: Bool) -> UILabel {
        let font = UIFont.preferredFont(forTextStyle: .footnote)
        let nameFont = UIFont(descriptor: font.fontDescriptor.withSymbolicTraits(.traitBold) ?? font.fontDescriptor, size: 0)
        let byline = NSMutableAttributedString(string: isOwn ? String(localized: "You") : comment.user.displayName,
                                               attributes: [.font: nameFont, .foregroundColor: bodyColor])
        var details = [CommentPreviewCommentView.dateFormatter.localizedString(for: comment.createDate, relativeTo: Date())]
        if let userRating = comment.userRating {
            details.append(String(format: NSLocalizedString("rated %@", comment: ""), "\(userRating)"))
        }
        byline.append(NSAttributedString(string: " · " + details.joined(separator: " · "),
                                         attributes: [.font: font, .foregroundColor: UIColor.secondaryLabel]))

        let label = UILabel()
        label.adjustsFontForContentSizeCategory = true
        label.attributedText = byline
        return label
    }

    /// The pill the app shows reactions in: the three most used, then the score.
    private static func reactionsView(_ reactions: ReactionSummary) -> UIView {
        var container = AttributeContainer()
        container.font = .caption
        var configuration = UIButton.Configuration.gray()
        configuration.attributedTitle = AttributedString("\(reactions.distribution.top3Emojis) \(reactions.distribution.score)", attributes: container)
        configuration.buttonSize = .mini

        let button = UIButton(configuration: configuration)
        button.tintColor = .label
        button.isUserInteractionEnabled = false
        return button
    }

    /// A stack view stretches what it arranges; this keeps `view` at its own width.
    private static func leadingAligned(_ view: UIView) -> UIView {
        let container = UIView()
        view.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(view)
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: container.topAnchor),
            view.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            view.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            view.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor)
        ])
        return container
    }

    private func loadAvatar() {
        guard let avatarURL = comment.user.avatarURL else { return }
        Task { [weak self] in
            let image = await CommentPreview.image(at: avatarURL, maxPixelSize: 120)
            guard let self = self, let image = image else { return }
            self.avatarView.image = image
        }
    }
}

// MARK: - GIF

/// A comment's GIF as a still: an extension has too little memory to play it, and the app does once the comment is open.
private final class CommentPreviewGIFView: UIView {
    var isBlurred: Bool {
        didSet {
            blurView.isHidden = isBlurred == false
        }
    }

    private let height: CGFloat = 110
    private let imageView = UIImageView()
    private let blurView = UIVisualEffectView(effect: UIBlurEffect(style: .regular))
    private lazy var widthConstraint = widthAnchor.constraint(equalToConstant: height * 4 / 3)

    init(url: URL, isBlurred: Bool) {
        self.isBlurred = isBlurred
        super.init(frame: .zero)

        backgroundColor = .secondarySystemFill
        clipsToBounds = true
        layer.cornerRadius = 12
        layer.cornerCurve = .continuous
        isAccessibilityElement = true
        accessibilityLabel = String(localized: "Attached GIF")

        imageView.contentMode = .scaleAspectFill
        blurView.isHidden = isBlurred == false

        let badgeLabel = UILabel()
        badgeLabel.text = "GIF"
        badgeLabel.font = .systemFont(ofSize: 11, weight: .bold)
        badgeLabel.textColor = .white
        badgeLabel.textAlignment = .center
        badgeLabel.backgroundColor = UIColor.black.withAlphaComponent(0.7)
        badgeLabel.clipsToBounds = true
        badgeLabel.layer.cornerRadius = 6

        for subview in [imageView, blurView, badgeLabel] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            addSubview(subview)
        }
        widthConstraint.priority = .defaultHigh
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: height),
            widthConstraint,
            imageView.topAnchor.constraint(equalTo: topAnchor),
            imageView.bottomAnchor.constraint(equalTo: bottomAnchor),
            imageView.leadingAnchor.constraint(equalTo: leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: trailingAnchor),
            blurView.topAnchor.constraint(equalTo: topAnchor),
            blurView.bottomAnchor.constraint(equalTo: bottomAnchor),
            blurView.leadingAnchor.constraint(equalTo: leadingAnchor),
            blurView.trailingAnchor.constraint(equalTo: trailingAnchor),
            badgeLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            badgeLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
            badgeLabel.widthAnchor.constraint(equalToConstant: 34),
            badgeLabel.heightAnchor.constraint(equalToConstant: 20)
        ])

        Task { [weak self] in
            let image = await CommentPreview.image(at: url, maxPixelSize: 600)
            guard let self = self, let image = image, image.size.height > 0 else { return }
            self.imageView.image = image
            // The height stays put, so a GIF that arrives late moves nothing below it.
            self.widthConstraint.constant = self.height * image.size.width / image.size.height
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

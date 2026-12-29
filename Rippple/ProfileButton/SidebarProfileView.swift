//
//  SidebarProfileView.swift
//  Rippple
//
//  Created by Kevin Cador on 15/12/2026.
//  Copyright © Trakt. All rights reserved.
//

import Kingfisher
import Receiver
import UIKit

final class SidebarProfileView: UIView {
    static let height: CGFloat = 48

    #if targetEnvironment(macCatalyst)
    // The avatar and the name are placed as in Apple Music's sidebar. The ring lines up with the section chevrons.
    static let horizontalMargin: CGFloat = 8
    private static let avatarSize: CGFloat = 28
    private static let avatarLeading: CGFloat = 10
    private static let nameSpacing: CGFloat = 6
    private static let nameFontSize: CGFloat = 13
    private static let subtitleFontSize: CGFloat = 11
    private static let progressSize: CGFloat = 20
    private static let watchingButtonWidth: CGFloat = 28
    #else
    // These line the avatar, the name and the ring up with the icons, titles and chevrons of the sidebar's rows.
    static let horizontalMargin: CGFloat = 16
    private static let avatarSize: CGFloat = 28
    private static let avatarLeading: CGFloat = 16
    private static let nameSpacing: CGFloat = 11
    private static let nameFontSize: CGFloat = 17
    private static let subtitleFontSize: CGFloat = 13
    private static let progressSize: CGFloat = 24
    private static let watchingButtonWidth: CGFloat = 44
    #endif

    let profileButton: UIButton = {
        let button = UIButton(type: .custom)
        button.focusEffect = nil
        button.accessibilityLabel = String(localized: "Profile")
        return button
    }()

    private let avatarImageView: UIImageView = {
        let imageView = UIImageView()
        imageView.contentMode = .scaleAspectFill
        imageView.backgroundColor = .ripppleSecondaryBackground
        imageView.layer.cornerRadius = SidebarProfileView.avatarSize / 2.0
        imageView.layer.masksToBounds = true
        return imageView
    }()

    private let nameLabel: UILabel = {
        let label = UILabel()
        label.font = UIFontMetrics(forTextStyle: .body).scaledFont(for: .systemFont(ofSize: SidebarProfileView.nameFontSize, weight: .semibold))
        label.adjustsFontForContentSizeCategory = true
        label.maximumContentSizeCategory = .extraExtraLarge
        label.textColor = .label
        return label
    }()

    private let subtitleLabel: UILabel = {
        let label = UILabel()
        label.font = UIFontMetrics(forTextStyle: .footnote).scaledFont(for: .systemFont(ofSize: SidebarProfileView.subtitleFontSize))
        label.adjustsFontForContentSizeCategory = true
        label.maximumContentSizeCategory = .extraExtraLarge
        label.textColor = .secondaryLabel
        return label
    }()

    private let watchingButton: UIButton = {
        let button = UIButton(type: .custom)
        button.focusEffect = nil
        button.accessibilityLabel = String(localized: "Currently Watching")
        button.toolTip = "Currently Watching"
        return button
    }()

    private let progressView: CircularProgressView = {
        let view = CircularProgressView()
        view.isUserInteractionEnabled = false
        view.thicknessRatio = 0.24
        return view
    }()

    private let contextMenu = MediaContextMenuInteractionDelegate()

    private let disposeBag = DisposeBag()

    private var username: String?

    override init(frame: CGRect) {
        super.init(frame: frame)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    private func setup() {
        let labelsStackView = UIStackView(arrangedSubviews: [nameLabel, subtitleLabel])
        labelsStackView.axis = .vertical

        let profileStackView = UIStackView(arrangedSubviews: [avatarImageView, labelsStackView])
        profileStackView.spacing = SidebarProfileView.nameSpacing
        profileStackView.alignment = .center
        profileStackView.isUserInteractionEnabled = false
        profileStackView.translatesAutoresizingMaskIntoConstraints = false
        profileButton.addSubview(profileStackView)

        progressView.translatesAutoresizingMaskIntoConstraints = false
        watchingButton.addSubview(progressView)

        let stackView = UIStackView(arrangedSubviews: [profileButton, watchingButton])
        stackView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stackView)

        // Below required, so the stack view can collapse the button while it is hidden.
        let watchingButtonWidthConstraint = watchingButton.widthAnchor.constraint(equalToConstant: SidebarProfileView.watchingButtonWidth)
        watchingButtonWidthConstraint.priority = UILayoutPriority(999)

        NSLayoutConstraint.activate([
            stackView.topAnchor.constraint(equalTo: topAnchor),
            stackView.bottomAnchor.constraint(equalTo: bottomAnchor),
            stackView.leadingAnchor.constraint(equalTo: leadingAnchor),
            stackView.trailingAnchor.constraint(equalTo: trailingAnchor),

            profileStackView.leadingAnchor.constraint(equalTo: profileButton.leadingAnchor, constant: SidebarProfileView.avatarLeading),
            profileStackView.trailingAnchor.constraint(lessThanOrEqualTo: profileButton.trailingAnchor, constant: -8),
            profileStackView.centerYAnchor.constraint(equalTo: profileButton.centerYAnchor),
            avatarImageView.widthAnchor.constraint(equalToConstant: SidebarProfileView.avatarSize),
            avatarImageView.heightAnchor.constraint(equalToConstant: SidebarProfileView.avatarSize),

            watchingButtonWidthConstraint,
            progressView.centerXAnchor.constraint(equalTo: watchingButton.centerXAnchor),
            progressView.centerYAnchor.constraint(equalTo: watchingButton.centerYAnchor),
            progressView.widthAnchor.constraint(equalToConstant: SidebarProfileView.progressSize),
            progressView.heightAnchor.constraint(equalToConstant: SidebarProfileView.progressSize)
        ])

        updateProgressColors()
        registerForTraitChanges([UITraitUserInterfaceStyle.self], action: #selector(updateProgressColors))

        contextMenu.referenceView = progressView
        watchingButton.addInteraction(UIContextMenuInteraction(delegate: contextMenu))
        watchingButton.addAction(UIAction { [weak self] _ in
            guard let self = self else { return }
            UIApplication.shared.switchToCurrentlyWatching(zoomSourceView: self.progressView)
        }, for: .touchUpInside)

        // The settings only come once Trakt has answered. The user kept from the last launch is there now.
        update(user: UserManager.shared.currentUser)
        onSettingsChangedReceiver.listen { [weak self] settings in
            guard let self = self else { return }
            self.update(user: settings?.user)
        }.disposed(by: disposeBag)

        update(watchingItem: WatchingManager.shared.watchingItem)
        WatchingManager.shared.onWatchingItemChangedReceiver.listen { [weak self] watchingItem, _ in
            guard let self = self else { return }
            self.update(watchingItem: watchingItem)
        }.disposed(by: disposeBag)

        WatchingManager.shared.onProgressChangedReceiver.hotOnly().listen { [weak self] progress in
            guard let self = self else { return }
            self.update(progress: progress)
        }.disposed(by: disposeBag)
    }

    private func update(user: User?) {
        nameLabel.text = user?.name ?? String(localized: "Profile")
        username = user?.username
        updateSubtitle(watchingItem: WatchingManager.shared.watchingItem)

        let placeholder = UIImage(imageLiteralResourceName: "bg_placeholder_avatar_small")
        guard let avatarURL = user?.images?.avatar.full else {
            avatarImageView.kf.cancelDownloadTask()
            avatarImageView.image = placeholder
            return
        }

        let size = CGSize(width: SidebarProfileView.avatarSize, height: SidebarProfileView.avatarSize)
        let options: KingfisherOptionsInfo = [.scaleFactor(traitCollection.displayScale),
                                              .processor(RoundCornerImageProcessor(cornerRadius: size.height / 2.0, targetSize: size)),
                                              .keepCurrentImageWhileLoading,
                                              .loadDiskFileSynchronously]
        avatarImageView.kf.setImage(with: avatarURL,
                                    placeholder: placeholder,
                                    options: ImagesManager.shared.avatarOptions(for: avatarURL, adding: options))
    }

    private func update(watchingItem: WatchingItem?) {
        contextMenu.media = watchingItem?.show?.mediaModel ?? watchingItem?.movie?.mediaModel
        watchingButton.isHidden = watchingItem == nil
        updateSubtitle(watchingItem: watchingItem)
        update(progress: WatchingManager.shared.latestProgress)
    }

    private func updateSubtitle(watchingItem: WatchingItem?) {
        if let title = watchingItem?.show?.title ?? watchingItem?.movie?.title {
            subtitleLabel.text = String(format: NSLocalizedString("Watching %@", comment: ""), "\(title)")
        } else {
            subtitleLabel.text = username
        }
        subtitleLabel.isHidden = subtitleLabel.text == nil
        profileButton.accessibilityValue = [nameLabel.text, subtitleLabel.text].compactMap { $0 }.joined(separator: ", ")
    }

    private func update(progress: Double) {
        progressView.updateProgress(CGFloat(progress), animated: false)
        watchingButton.accessibilityValue = min(max(progress, 0), 1).formatted(.percent.precision(.fractionLength(0)))
    }

    @objc private func updateProgressColors() {
        let color = UIColor.label.resolvedColor(with: traitCollection)
        progressView.trackTintColor = color.withAlphaComponent(0.25)
        progressView.progressTintColor = color
    }
}

//
//  FollowingCollectionViewCell.swift
//  Rippple
//
//  Created by Kevin Cador on 11/01/2018.
//  Copyright © Trakt. All rights reserved.
//

import Kingfisher
import UIKit

final class FollowingCollectionViewCell: UICollectionViewCell {
    @IBOutlet var avatarImageView: UIImageView!

    private let ringView = CircularProgressView()

    private let filter = RoundCornerImageProcessor(
        cornerRadius: 32.0,
        targetSize: CGSize(width: 64.0, height: 64.0)
    )

    override func awakeFromNib() {
        super.awakeFromNib()

        contentView.autoresizingMask = .flexibleHeight

        avatarImageView.layer.cornerRadius = avatarImageView.bounds.height / 2.0
        avatarImageView.layer.borderWidth = 1
        avatarImageView.layer.borderColor = UIColor.tertiarySystemFill.cgColor
        avatarImageView.clipsToBounds = true

        ringView.translatesAutoresizingMaskIntoConstraints = false
        ringView.isUserInteractionEnabled = false
        ringView.isHidden = true
        contentView.addSubview(ringView)
        NSLayoutConstraint.activate([
            ringView.centerXAnchor.constraint(equalTo: avatarImageView.centerXAnchor),
            ringView.centerYAnchor.constraint(equalTo: avatarImageView.centerYAnchor),
            ringView.widthAnchor.constraint(equalTo: avatarImageView.widthAnchor, constant: 12),
            ringView.heightAnchor.constraint(equalTo: ringView.widthAnchor)
        ])
        ringView.thicknessRatio = 2.5 / 38

        isAccessibilityElement = true
        accessibilityTraits = .button

        maximumContentSizeCategory = .large
    }

    var user: User! {
        didSet {
            // Setting the same person again would blank their avatar for a moment.
            if user == oldValue { return }

            accessibilityLabel = user.name

            if let images = user.images {
                avatarImageView.kf.setImage(with: images.avatar.full,
                                            placeholder: #imageLiteral(resourceName: "bg_placeholder_avatar_big"),
                                            options: ImagesManager.shared.avatarOptions(for: images.avatar.full, adding: [.scaleFactor(traitCollection.displayScale), .processor(filter)]))
            } else {
                avatarImageView.image = #imageLiteral(resourceName: "bg_placeholder_avatar_big")
            }
        }
    }

    /// The ring fills up while they watch, stays empty once they watched recently, and is gone when they're quiet.
    var activity: FollowingActivity? {
        didSet {
            let tint = UIColor(asset: .globalTint).resolvedColor(with: traitCollection)
            ringView.progressTintColor = tint
            ringView.trackTintColor = tint.withAlphaComponent(0.25)

            switch activity {
            case .watching(let progress):
                ringView.isHidden = false
                ringView.updateProgress(progress, animated: false)
                accessibilityValue = String(localized: "Watching now")
            case .recent:
                ringView.isHidden = false
                ringView.updateProgress(0, animated: false)
                accessibilityValue = String(localized: "Watched recently")
            case nil:
                ringView.isHidden = true
                accessibilityValue = nil
            }
        }
    }
}

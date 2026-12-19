//
//  ProfileButton.swift
//  Rippple
//
//  Created by Kevin Cador on 27/12/2018.
//  Copyright © Trakt. All rights reserved.
//

import Kingfisher
import Receiver
import UIKit

final class ProfileButton: UIButton {
    private let disposeBag = DisposeBag()

    required init?(coder aDecoder: NSCoder) {
        super.init(coder: aDecoder)
        setup()
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        setup()
    }

    private func setup() {
        sizeToFit()
        #if !targetEnvironment(macCatalyst)
        let size: CGFloat = 30
        #else
        let size: CGFloat = 24
        #endif

        imageView?.layer.cornerRadius = size / 2.0
        imageView?.layer.cornerCurve = .continuous
        imageView?.layer.masksToBounds = true
        imageView?.backgroundColor = UIColor.ripppleSecondaryBackground
        imageView?.layer.borderWidth = 1
        imageView?.layer.borderColor = UIColor.tertiarySystemFill.cgColor

        // The button sets its placeholder itself, before the avatar. An avatar in memory is already there when `setup`
        // returns: a placeholder set after that would cover it.
        setImage(UIImage(imageLiteralResourceName: "bg_placeholder_avatar_small"), for: .normal)

        // The settings only come once Trakt has answered. The user kept from the last launch has the avatar now.
        loadAvatar(of: UserManager.shared.currentUser, size: size)
        onSettingsChangedReceiver.listen { [weak self] settings in
            guard let self = self else { return }
            self.loadAvatar(of: settings?.user, size: size)
        }.disposed(by: disposeBag)
    }

    private func loadAvatar(of user: User?, size: CGFloat) {
        guard let avatarURL = user?.images?.avatar.full else { return }

        let processor = RoundCornerImageProcessor(cornerRadius: size / 2.0,
                                                  targetSize: .init(width: size, height: size))
        // The avatar on disk is a few kilobytes at this size, so it is read here and now: the button has it on its
        // first frame.
        let options: KingfisherOptionsInfo = [.scaleFactor(traitCollection.displayScale), .processor(processor), .keepCurrentImageWhileLoading, .loadDiskFileSynchronously]
        kf.setImage(with: avatarURL,
                    for: .normal,
                    options: ImagesManager.shared.avatarOptions(for: avatarURL, adding: options), completionHandler: { [weak self] _ in
                        guard let self = self else { return }
                        self.sizeToFit()
                    })
    }
}

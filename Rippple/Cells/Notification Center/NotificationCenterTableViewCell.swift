//
//  NotificationCenterTableViewCell.swift
//  Rippple
//
//  Created by Kevin Cador on 28/04/2023.
//  Copyright © Trakt. All rights reserved.
//

import Kingfisher
import UIKit

final class NotificationCenterTableViewCell: TintedCanvasTableViewCell {
    @IBOutlet var artwork: UIImageView!
    @IBOutlet var title: UILabel!
    @IBOutlet var subtitle: UILabel!
    @IBOutlet var body: UILabel!
    @IBOutlet var date: UILabel!

    override func awakeFromNib() {
        super.awakeFromNib()

        selectionStyle = .none
        artwork.layer.cornerRadius = 6
        artwork.layer.cornerCurve = .continuous
        artwork.layer.borderWidth = 1
        artwork.layer.borderColor = UIColor.tertiarySystemFill.cgColor
        artwork.backgroundColor = .tertiarySystemFill
    }

    /// Shows the art the notification arrived with, cropped to a square as iOS crops it.
    func showArtwork(_ image: String?) {
        let imageURL = image.flatMap { URL(string: $0) }
        artwork.isHidden = imageURL == nil
        artwork.kf.setImage(with: imageURL,
                            options: ImagesManager.shared.options(adding: [.scaleFactor(traitCollection.displayScale),
                                                                           .processor(DownsamplingImageProcessor(size: CGSize(width: 64, height: 36)))])) { [weak self] result in
            guard let self = self,
                  case .failure(let error) = result,
                  error.isTaskCancelled == false,
                  error.isNotCurrentTask == false else { return }
            self.artwork.isHidden = true
            self.invalidateIntrinsicContentSize()
        }
    }
}

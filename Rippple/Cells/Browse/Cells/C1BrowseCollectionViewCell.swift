//
//  C1BrowseCollectionViewCell.swift
//  Rippple
//
//  Created by Kevin Cador on 28/06/2023.
//  Copyright © Trakt. All rights reserved.
//

import UIKit

final class C1BrowseCollectionViewCell: UICollectionViewCell {
    @IBOutlet var backdrop: BackdropImageView!
    @IBOutlet var logo: LogoImageView?

    @IBOutlet var playButton: UIButton?

    var notes: String?
    var media: MediaModel! {
        didSet {
            switch media! {
            case .movie:
                backdrop.media = media
                logo?.media = media
            case .show(let show):
                let media = show.mediaModel
                backdrop.media = media
                logo?.media = media
            case .episode(_, let show):
                let media = show.mediaModel
                backdrop.media = media
                logo?.media = media
            case .season(_, let show):
                let media = show.mediaModel
                backdrop.media = media
                logo?.media = media
            default:
                fatalError("Case not handled")
            }
            hideLogoIfBackdropHasText()

            if let notes = notes, URL(string: notes) != nil {
                playButton?.layer.shadowOffset = CGSize(width: 0, height: 0)
                playButton?.layer.shadowOpacity = 0.33
                playButton?.layer.shadowRadius = 5.0
                playButton?.isHidden = false
            } else {
                playButton?.isHidden = true
            }
        }
    }

    override func awakeFromNib() {
        super.awakeFromNib()

        // The same play button as on the Trailers page.
        let playSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 48)
            .applying(UIImage.SymbolConfiguration(paletteColors: [.white, UIColor.black.withAlphaComponent(0.4)]))
        playButton?.configuration?.image = UIImage(systemName: "play.circle.fill")
        playButton?.configuration?.preferredSymbolConfigurationForImage = playSymbolConfiguration
        backdrop.layer.cornerRadius = ViewRadius.large.rawValue
        backdrop.layer.cornerCurve = .continuous
        backdrop.layer.masksToBounds = true
        backdrop.backgroundColor = UIColor.tertiarySystemFill
        backdrop.layer.borderWidth = 1
        backdrop.layer.borderColor = UIColor.tertiarySystemFill.cgColor

        backdrop.completion = { [weak self] _ in
            guard let self = self else { return }
            self.hideLogoIfBackdropHasText()
        }

        if let logo = logo {
            backdrop.addSubview(logo)

            logo.clipsToBounds = false
            logo.layer.masksToBounds = false
            logo.layer.shadowColor = UIColor.black.cgColor
            logo.layer.shadowOffset = CGSize(width: 0, height: 0)
            logo.layer.shadowOpacity = 1.0
            logo.layer.shadowRadius = 5.0
        }
    }

    @IBAction func playTrailer(_ sender: Any) {
        guard let notes = notes, let url = URL(string: notes) else { return }
        UIApplication.shared.open(url)
    }

    /// A backdrop with text on it already shows the title, so a logo on top would write it twice.
    private func hideLogoIfBackdropHasText() {
        logo?.isHidden = backdrop.imageLanguage != nil
    }
}

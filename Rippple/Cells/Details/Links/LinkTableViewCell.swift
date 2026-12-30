//
//  LinkTableViewCell.swift
//  Rippple
//
//  Created by Kevin Cador on 17/09/2021.
//  Copyright © Trakt. All rights reserved.
//

import SafariServices
import UIKit

final class LinkTableViewCell: TintedCanvasTableViewCell {
    @IBOutlet var title: UILabel!
    @IBOutlet var subtitle: UILabel!

    @IBOutlet var card: CardView!

    @IBOutlet var actions: UIButton!

    var cardType: CardType = .middle {
        didSet {
            card.cardType = cardType
        }
    }

    /// The link's options menu; a row without a URL shows a disclosure chevron instead.
    var url: URL? {
        didSet {
            subtitle.text = url.map(displayString)
            subtitle.isHidden = url == nil

            guard let url = url else {
                actions.menu = nil
                actions.setImage(UIImage(systemName: "chevron.right"), for: .normal)
                actions.isEnabled = false
                return
            }
            actions.menu = menu(for: url)
            actions.setImage(UIImage(systemName: "ellipsis"), for: .normal)
            actions.isEnabled = true
        }
    }

    override func awakeFromNib() {
        super.awakeFromNib()

        contentView.backgroundColor = .clear
        backgroundColor = .clear
        actions.showsMenuAsPrimaryAction = true
        subtitle.isHidden = true
    }

    private func displayString(for url: URL) -> String {
        guard let host = url.host() else { return url.absoluteString }
        let address = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        let path = url.path().hasSuffix("/") ? String(url.path().dropLast()) : url.path()
        return address + path
    }

    private func present(_ viewController: UIViewController) {
        guard var presenter = window?.rootViewController else { return }
        while let presented = presenter.presentedViewController {
            presenter = presented
        }
        viewController.popoverPresentationController?.sourceItem = actions
        presenter.present(viewController, animated: true)
    }

    private func menu(for url: URL) -> UIMenu {
        UIMenu(children: [
            UIAction(title: String(localized: "Open in App"), image: UIImage(systemName: "arrow.up.forward.app")) { [weak self] _ in
                guard let self = self else { return }
                self.present(SFSafariViewController(url: url))
            },
            UIAction(title: String(localized: "Open in Safari"), image: UIImage(systemName: "safari")) { _ in
                UIApplication.shared.open(url)
            },
            UIAction(title: String(localized: "Share Link"), image: UIImage(systemName: "square.and.arrow.up")) { [weak self] _ in
                guard let self = self else { return }
                self.present(UIActivityViewController(activityItems: [url], applicationActivities: nil))
            }
        ])
    }
}

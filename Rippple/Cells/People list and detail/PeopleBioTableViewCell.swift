//
//  PeopleBioTableViewCell.swift
//  Rippple
//
//  Created by Kevin Cador on 12/01/2019.
//  Copyright © Trakt. All rights reserved.
//

import UIKit

final class PeopleBioTableViewCell: TintedCanvasTableViewCell {
    @IBOutlet var biography: LinkEnabledLabel!
    @IBOutlet var card: CardView!
    @IBOutlet var cardBottomConstraint: NSLayoutConstraint!

    var cardType: CardType = .alone {
        didSet {
            card.cardType = cardType
            cardBottomConstraint.constant = cardType == .top || cardType == .middle ? 0 : 4
        }
    }

    private let markdownParser: SpoilerMarkdownParser = {
        let parser = SpoilerMarkdownParser(font: UIFont.preferredFont(forTextStyle: .body), color: .label)
        parser.spoilerStrategy = .showAllSpoilers
        return parser
    }()

    var person: Person! {
        didSet {
            biography.attributedText = markdownParser.parse(person.biography ?? "")
        }
    }
}

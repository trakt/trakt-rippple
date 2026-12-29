//
//  RateTableViewCell.swift
//  Rippple
//
//  Created by Kevin Cador on 28/08/2019.
//  Copyright © Trakt. All rights reserved.
//

import UIKit

final class RateTableViewCell: TintedCanvasTableViewCell {
    @IBOutlet var actionTitle: UILabel!
    @IBOutlet var actionEmoji: UILabel!

    var currentRating = false {
        didSet {
            if currentRating {
                actionTitle.textColor = UIColor(asset: .globalTint)
//                actionTitle.font = actionTitle.font.bold()
            } else {
                actionTitle.textColor = .label
                actionTitle.font = UIFont.preferredFont(forTextStyle: .body)
            }
        }
    }

    var rating = 0 {
        didSet {
            switch rating {
            case 1:
                actionEmoji.text = "😴"
                actionTitle.text = String(localized: "1 - I fell asleep")
            case 2:
                actionEmoji.text = "😩"
                actionTitle.text = String(localized: "2 - Terrible")
            case 3:
                actionEmoji.text = "👎"
                actionTitle.text = String(localized: "3 - Bad")
            case 4:
                actionEmoji.text = "🙁"
                actionTitle.text = String(localized: "4 - Poor")
            case 5:
                actionEmoji.text = "😐"
                actionTitle.text = String(localized: "5 - Meh")
            case 6:
                actionEmoji.text = "😌"
                actionTitle.text = String(localized: "6 - Fair")
            case 7:
                actionEmoji.text = "👍"
                actionTitle.text = String(localized: "7 - Good")
            case 8:
                actionEmoji.text = "👏"
                actionTitle.text = String(localized: "8 - Great")
            case 9:
                actionEmoji.text = "👌"
                actionTitle.text = String(localized: "9 - Superb")
            case 10:
                actionEmoji.text = "💯"
                actionTitle.text = String(localized: "10 - Masterpiece")
            default:
                fatalError()
            }
        }
    }

    override func setSelected(_ selected: Bool, animated: Bool) {
        super.setSelected(selected, animated: animated)
        if selected || currentRating {
            actionTitle.textColor = UIColor(asset: .globalTint)
//            actionTitle.font = actionTitle.font.bold()
        } else {
            actionTitle.textColor = .label
            actionTitle.font = UIFont.preferredFont(forTextStyle: .body)
        }
    }

    override func setHighlighted(_ highlighted: Bool, animated: Bool) {
        super.setHighlighted(highlighted, animated: animated)
        if highlighted || currentRating {
            actionTitle.textColor = UIColor(asset: .globalTint)
//            actionTitle.font = actionTitle.font.bold()
        } else {
            actionTitle.textColor = .label
            actionTitle.font = UIFont.preferredFont(forTextStyle: .body)
        }
    }
}

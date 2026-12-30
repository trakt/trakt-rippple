//
//  SwiftMessage.swift
//  Rippple
//
//  Created by Kevin Cador on 11/01/2018.
//  Copyright © Trakt. All rights reserved.
//

import UIKit

final class RipppleBannerMessage: UIView {
    @IBOutlet var message: UILabel!
    @IBOutlet var pillView: UIVisualEffectView!
    @IBOutlet var subtext: UILabel!

    private let relativeDateTimeFormatter: RelativeDateTimeFormatter = {
        let dateFormatter = RelativeDateTimeFormatter()
        dateFormatter.locale = .ripppleDisplay
        dateFormatter.unitsStyle = .abbreviated
        dateFormatter.dateTimeStyle = .named
        dateFormatter.formattingContext = .standalone
        return dateFormatter
    }()

    private var timer: Timer?

    var date: Date? {
        didSet {
            if let date = date {
                AppManager.shared.isUserInteractionEnabledWithLayer = false
                subtext.text = String(format: NSLocalizedString("Retrying %@", comment: ""), "\(relativeDateTimeFormatter.localizedString(for: date, relativeTo: Date()))")
                timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { _ in
                    if date < Date.now {
                        self.timer?.invalidate()
                        AppManager.shared.isUserInteractionEnabledWithLayer = true
                        return
                    }
                    AppManager.shared.isUserInteractionEnabledWithLayer = false
                    self.subtext.text = String(format: NSLocalizedString("Retrying %@", comment: ""), "\(self.relativeDateTimeFormatter.localizedString(for: date, relativeTo: Date()))")
                }
            }
        }
    }

    func applyGlass(tintColor: UIColor?) {
        let effect = UIGlassEffect(style: .regular)
        effect.tintColor = tintColor
        pillView.effect = effect
        pillView.cornerConfiguration = .capsule()

        message.textColor = tintColor == nil ? .label : .white
        subtext.textColor = tintColor == nil ? .secondaryLabel : .white.withAlphaComponent(0.8)
    }
}

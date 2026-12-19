//
//  ActivityPunchcardTableViewCell.swift
//  Rippple
//
//  Created by Kevin Cador on 10/07/2026.
//  Copyright © Trakt. All rights reserved.
//

import UIKit

final class ActivityPunchcardTableViewCell: TintedCanvasTableViewCell {
    static let reuseIdentifier = "activity punchcard"
    private static let punchcardHorizontalInset: CGFloat = 40

    static func visibleDayCount(for containerWidth: CGFloat) -> Int {
        let width = max(containerWidth - punchcardHorizontalInset, 0)
        return ActivityPunchcardMetrics.dimensionCount(for: width)
            * ActivityPunchcardMetrics.rowCount
    }

    @IBOutlet private var cardView: CardView!
    @IBOutlet private var punchcardPlaceholderView: UIView!
    @IBOutlet private var punchcardPlaceholderHeightConstraint: NSLayoutConstraint!

    private var activityCounts = [Date: Int]()
    private var isLoading = false
    private var referenceDate: Date = .now
    private var hostingController: RipppleHostingController<ActivityPunchcardView>!

    override func awakeFromNib() {
        super.awakeFromNib()
        // The punches stretch to fill the card's width, so the card keeps one height whatever its width or its state.
        punchcardPlaceholderHeightConstraint.constant = ActivityPunchcardMetrics.gridLength(for: ActivityPunchcardMetrics.rowCount)
        installPunchcardView()
    }

    func setup(activityCounts: [Date: Int],
               isLoading: Bool = false,
               referenceDate: Date = .now) {
        self.activityCounts = activityCounts
        self.isLoading = isLoading
        self.referenceDate = referenceDate
        hostingController.setRootView(makePunchcardView())
    }

    private func installPunchcardView() {
        hostingController = RipppleHostingController(rootView: makePunchcardView())
        hostingController.view.backgroundColor = .clear
        hostingController.view.translatesAutoresizingMaskIntoConstraints = false
        punchcardPlaceholderView.addSubview(hostingController.view)

        NSLayoutConstraint.activate([
            hostingController.view.topAnchor.constraint(equalTo: punchcardPlaceholderView.topAnchor),
            hostingController.view.leadingAnchor.constraint(equalTo: punchcardPlaceholderView.leadingAnchor),
            hostingController.view.trailingAnchor.constraint(equalTo: punchcardPlaceholderView.trailingAnchor),
            hostingController.view.bottomAnchor.constraint(equalTo: punchcardPlaceholderView.bottomAnchor)
        ])
    }

    private func makePunchcardView() -> ActivityPunchcardView {
        return ActivityPunchcardView(activityCounts: activityCounts,
                                     isLoading: isLoading,
                                     referenceDate: referenceDate,
                                     tint: UIColor(asset: .globalTint),
                                     fillsAvailableSpace: true)
    }
}

//
//  SeasonsRatingsLegendViewController.swift
//  Rippple
//
//  Created by Kevin Cador on 09/01/2022.
//  Copyright © Trakt. All rights reserved.
//

import UIKit

final class SeasonsRatingsLegendViewController: UITableViewController {
    var media: MediaModel! {
        didSet {
            if media.show == nil { fatalError("Not okay") }
            tableView.reloadData()
        }
    }

    var seasons: [Season]? {
        didSet {
            tableView.reloadData()
        }
    }

    @IBOutlet var ratingChartLabels: [UILabel]!

    override func viewDidLoad() {
        super.viewDidLoad()

        if let sheet = navigationController?.sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.selectedDetentIdentifier = .medium
            sheet.largestUndimmedDetentIdentifier = .medium
        }

        for ratingChartLabel in ratingChartLabels {
            ratingChartLabel.layer.cornerRadius = ViewRadius.medium.rawValue
            ratingChartLabel.layer.cornerCurve = .continuous
            ratingChartLabel.clipsToBounds = true
            ratingChartLabel.layer.borderColor = UIColor.tertiarySystemFill.cgColor
            ratingChartLabel.layer.borderWidth = 1
            ratingChartLabel.maximumContentSizeCategory = .extraExtraExtraLarge
        }
    }

    @IBAction func done(_ sender: Any) {
        dismiss(animated: true, completion: nil)
    }

    override func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
        return UITableView.automaticDimension
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        if section == 1 {
            guard let seasons = seasons else { return nil }
            var episodesCount = 0
            var ratingsCount = 0

            for season in seasons {
                guard let episodes = season.episodes else { continue }
                for episode in episodes where episode.firstAired != nil && episode.firstAired! < Date.now {
                    episodesCount += 1
                    ratingsCount += episode.votes ?? 0
                }
            }
            let numberFormatter = NumberFormatter()
            numberFormatter.numberStyle = .decimal
            if let firstEpisode = seasons.first?.episodes?.first?.firstAired, let lastEpisode = seasons.last?.episodes?.last?.firstAired {
                return String(format: NSLocalizedString("Based on %@ rating%@ on a total of %@ episode%@ that aired from %@ to %@.", comment: ""), "\(numberFormatter.string(from: NSNumber(value: ratingsCount))!)", "\(ratingsCount > 1 ? "s" : "")", "\(numberFormatter.string(from: NSNumber(value: episodesCount))!)", "\(episodesCount > 1 ? "s" : "")", "\(Calendar.current.dateComponents([.year], from: firstEpisode).year!)", "\(Calendar.current.dateComponents([.year], from: lastEpisode).year!)")
            }
            return String(format: NSLocalizedString("Based on %@ rating%@ on a total of %@ episode%@.", comment: ""), "\(numberFormatter.string(from: NSNumber(value: ratingsCount))!)", "\(ratingsCount > 1 ? "s" : "")", "\(numberFormatter.string(from: NSNumber(value: episodesCount))!)", "\(episodesCount > 1 ? "s" : "")")
        }
        return nil
    }
}

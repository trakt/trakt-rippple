//
//  TrailersViewController.swift
//  Rippple
//
//  Created by Kevin Cador on 29/11/2024.
//  Copyright © Trakt. All rights reserved.
//

import SwiftUI
import UIKit

final class TrailersViewController: UIViewController {
    var media: MediaModel?

    private let filter = VideoTypeFilter()
    private let filterButtonItem = UIBarButtonItem()

    override func viewDidLoad() {
        super.viewDidLoad()

        title = String(localized: "Videos")

        guard let media = media else { return }

        configureFilterButton()
        updateSubtitle()

        let hostingViewController = RipppleHostingController(rootView: TrailersView(mediaModel: media, filter: filter))
        addChild(hostingViewController)
        hostingViewController.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(hostingViewController.view)
        hostingViewController.didMove(toParent: self)

        NSLayoutConstraint.activate([
            hostingViewController.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            hostingViewController.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            hostingViewController.view.topAnchor.constraint(equalTo: view.topAnchor),
            hostingViewController.view.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
    }

    private func configureFilterButton() {
        filterButtonItem.accessibilityLabel = String(localized: "Filter Videos")
        filterButtonItem.image = UIImage(systemName: "line.3.horizontal.decrease")
        filterButtonItem.menu = filterMenu()
        filter.onChange = { [weak self] in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.navigationItem.rightBarButtonItem = self.filter.types.count > 1 ? self.filterButtonItem : nil
                self.updateSubtitle()
            }
        }
    }

    private func updateSubtitle() {
        switch filter.loadState {
        case .loading:
            navigationItem.subtitle = String(localized: "Loading...")
            return
        case .failed:
            navigationItem.subtitle = String(localized: "Couldn’t load videos")
            return
        case .loaded:
            break
        }

        let visibleTypes = filter.visibleTypes
        let count = visibleTypes.reduce(filter.untypedCount) { $0 + $1.count }
        let videos = count == 1 ? "1 Video" : String(format: NSLocalizedString("%@ Videos", comment: ""), "\(count)")

        if filter.types.count < 2 || visibleTypes.count == filter.types.count {
            navigationItem.subtitle = videos
        } else if visibleTypes.isEmpty {
            navigationItem.subtitle = String(localized: "No Types Selected")
        } else if visibleTypes.count <= 2 {
            navigationItem.subtitle = "\(visibleTypes.map(\.name.capitalized).joined(separator: ", ")) · \(videos)"
        } else {
            navigationItem.subtitle = String(format: NSLocalizedString("%@ Types · %@", comment: ""), "\(visibleTypes.count)", "\(videos)")
        }
    }

    private func filterMenu() -> UIMenu {
        let deferredMenuElement = UIDeferredMenuElement.uncached { [weak self] completion in
            guard let self = self else {
                completion([])
                return
            }
            let actions = self.filter.types.map { type in
                UIAction(title: "\(type.name.capitalized) · \(type.count)",
                         attributes: .keepsMenuPresented,
                         state: self.filter.hiddenTypes.contains(type.name) ? .off : .on) { [weak self] _ in
                    guard let self = self else { return }
                    self.filter.toggle(type.name)
                    self.filterButtonItem.menu = self.filterMenu()
                    self.updateSubtitle()
                }
            }
            completion([UIMenu(title: String(localized: "What do you want to see?"), options: .displayInline, children: actions)])
        }
        return UIMenu(children: [deferredMenuElement])
    }
}

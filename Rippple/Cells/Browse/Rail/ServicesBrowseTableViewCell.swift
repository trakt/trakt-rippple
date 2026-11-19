//
//  ServicesBrowseTableViewCell.swift
//  Rippple
//
//  Created by Kevin Cador on 12/08/2023.
//  Copyright © Trakt. All rights reserved.
//

import Receiver
import UIKit

class ServicesBrowseTableViewCell: TintedCanvasTableViewCell {
    @IBOutlet var collectionView: UICollectionView!

    weak var presentingViewController: UIViewController?

    private let disposeBag = DisposeBag()

    private var items = [StreamingService]() {
        didSet {
            collectionView.reloadData()
        }
    }

    /// Stays empty until the services available in the user's country are known, so their labels don't change.
    func loadItems() {
        items = ServicesBrowseTableViewCell.loadedServices
        StreamingServicesManager.shared.refresh()
    }

    private static var loadedServices: [StreamingService] {
        StreamingServicesManager.shared.isLoaded ? StreamingServicesManager.services : []
    }

    override func awakeFromNib() {
        super.awakeFromNib()

        collectionView.backgroundColor = .ripppleViewBackground
        collectionView.allowsFocus = false
        collectionView.delegate = self

        collectionView.register(UINib(nibName: "ServiceBrowseCollectionViewCell", bundle: nil), forCellWithReuseIdentifier: "cell")

        onStreamingServicesChangedReceiver.listen { [weak self] in
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.items = ServicesBrowseTableViewCell.loadedServices
            }
        }.disposed(by: disposeBag)
    }
}

extension ServicesBrowseTableViewCell: UICollectionViewDataSource, UICollectionViewDelegate {
    func numberOfSections(in collectionView: UICollectionView) -> Int {
        return 1
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        return items.count
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "cell", for: indexPath) as! ServiceBrowseCollectionViewCell

        let item = items[indexPath.row]
        cell.logoImageView.image = UIImage(named: item.logoName)

        return cell
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard let presentingViewController = presentingViewController else {
            return
        }

        let service = items[indexPath.row]
        // Retries a failed lookup; open pages and rails refetch once the country's services are known.
        StreamingServicesManager.shared.refresh()
        let filter = SavedFilter(section: "movies,shows", name: "On \(service.name)", path: "/media/trending", query: service.query, limit: nil)
        if let browseViewController = presentingViewController as? BrowseViewController {
            browseViewController.showBrowse(with: filter)
        } else {
            presentingViewController.performSegue(withIdentifier: "browse", sender: filter)
        }
    }
}

//
//  FollowingBrowseTableViewCell.swift
//  Rippple
//
//  Created by Kevin Cador on 02/12/2026.
//  Copyright © Trakt. All rights reserved.
//

import Receiver
import UIKit

final class FollowingBrowseTableViewCell: TintedCanvasTableViewCell {
    weak var presentingViewController: UIViewController?

    private let disposeBag = DisposeBag()

    private let collectionView: UICollectionView = {
        let layout = UICollectionViewFlowLayout()
        layout.scrollDirection = .horizontal
        layout.itemSize = CGSize(width: 80, height: 80)
        layout.minimumLineSpacing = 8
        layout.sectionInset = UIEdgeInsets(top: 0, left: 10, bottom: 8, right: 10)

        let collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        collectionView.showsHorizontalScrollIndicator = false
        collectionView.backgroundColor = .ripppleViewBackground
        collectionView.allowsFocus = false
        return collectionView
    }()

    private var users = [User]() {
        didSet {
            collectionView.reloadData()
        }
    }

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)

        selectionStyle = .none

        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.register(UINib(nibName: "FollowingCollectionViewCell", bundle: nil), forCellWithReuseIdentifier: "following")

        contentView.addSubview(collectionView)
        NSLayoutConstraint.activate([
            collectionView.topAnchor.constraint(equalTo: contentView.topAnchor),
            collectionView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            collectionView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            collectionView.heightAnchor.constraint(equalToConstant: 88)
        ])

        onFollowingActivityChangedReceiver.listen { [weak self] in
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.loadItems()
            }
        }.disposed(by: disposeBag)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func loadItems() {
        users = FollowingActivityManager.shared.activeFollowing
    }
}

extension FollowingBrowseTableViewCell: UICollectionViewDataSource, UICollectionViewDelegate {
    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        return users.count
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "following", for: indexPath) as! FollowingCollectionViewCell

        let user = users[indexPath.row]
        cell.user = user
        cell.activity = FollowingActivityManager.shared.activity(for: user)

        return cell
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        presentingViewController?.performSegue(withIdentifier: "user", sender: users[indexPath.row])
    }
}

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
        layout.sectionInset = UIEdgeInsets(top: 0, left: 10, bottom: 0, right: 10)

        let collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        collectionView.showsHorizontalScrollIndicator = false
        collectionView.backgroundColor = .ripppleViewBackground
        collectionView.allowsFocus = false
        return collectionView
    }()

    private enum Section {
        case following
    }

    private var dataSource: UICollectionViewDiffableDataSource<Section, User>!

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)

        selectionStyle = .none

        collectionView.delegate = self
        collectionView.register(UINib(nibName: "FollowingCollectionViewCell", bundle: nil), forCellWithReuseIdentifier: "following")

        dataSource = UICollectionViewDiffableDataSource<Section, User>(collectionView: collectionView) { collectionView, indexPath, user in
            let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "following", for: indexPath) as! FollowingCollectionViewCell
            cell.user = user
            cell.activity = FollowingActivityManager.shared.activity(for: user)
            return cell
        }

        contentView.addSubview(collectionView)
        NSLayoutConstraint.activate([
            collectionView.topAnchor.constraint(equalTo: contentView.topAnchor),
            collectionView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            collectionView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            collectionView.heightAnchor.constraint(equalToConstant: 80)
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
        let users = FollowingActivityManager.shared.activeFollowing.removingDuplicates()
        let shownUsers = Set(dataSource.snapshot().itemIdentifiers)

        var snapshot = NSDiffableDataSourceSnapshot<Section, User>()
        snapshot.appendSections([.following])
        snapshot.appendItems(users)
        // People already in the row keep their cell and its avatar: only their ring has to be set again.
        snapshot.reconfigureItems(users.filter { shownUsers.contains($0) })
        dataSource.apply(snapshot, animatingDifferences: false)
    }
}

extension FollowingBrowseTableViewCell: UICollectionViewDelegate {
    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard let user = dataSource.itemIdentifier(for: indexPath) else { return }
        presentingViewController?.performSegue(withIdentifier: "user", sender: user)
    }
}

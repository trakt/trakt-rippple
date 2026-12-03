//
//  FollowingStoryLikeViewController.swift
//  Rippple
//
//  Created by Kevin Cador on 11/01/2018.
//  Copyright © Trakt. All rights reserved.
//

import Receiver
import UIKit

final class FollowingStoryLikeViewController: UICollectionViewController {
    private enum Section {
        case following
    }

    private let disposeBag = DisposeBag()

    private var dataSource: UICollectionViewDiffableDataSource<Section, User>!

    override func viewDidLoad() {
        super.viewDidLoad()

        collectionView.allowsFocus = false
        collectionView?.register(UINib(nibName: "FollowingCollectionViewCell", bundle: nil), forCellWithReuseIdentifier: "following")

        dataSource = UICollectionViewDiffableDataSource<Section, User>(collectionView: collectionView) { collectionView, indexPath, user in
            let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "following", for: indexPath) as! FollowingCollectionViewCell
            cell.user = user
            cell.activity = FollowingActivityManager.shared.activity(for: user)
            return cell
        }
        reloadUsers()

        onFollowingActivityChangedReceiver.listen { [weak self] in
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.reloadUsers()
            }
        }.disposed(by: disposeBag)
    }

    private func reloadUsers() {
        let users = FollowingActivityManager.shared.orderedFollowing.removingDuplicates()
        let shownUsers = Set(dataSource.snapshot().itemIdentifiers)

        var snapshot = NSDiffableDataSourceSnapshot<Section, User>()
        snapshot.appendSections([.following])
        snapshot.appendItems(users)
        // People already in the row keep their cell and its avatar: only their ring has to be set again.
        snapshot.reconfigureItems(users.filter { shownUsers.contains($0) })
        dataSource.apply(snapshot, animatingDifferences: false)
    }

    override func prepare(for segue: UIStoryboardSegue, sender: Any?) {
        if let commentsViewController = segue.destination as? CommentsViewController, let user = sender as? User {
            let type = CommentsCoordinator.ListType.user(user)
            commentsViewController.coordinator = CommentsCoordinator(type: type)
        }
    }

    override func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard let user = dataSource.itemIdentifier(for: indexPath) else { return }
        performSegue(withIdentifier: "user", sender: user)
    }
}

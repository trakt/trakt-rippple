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
    private let disposeBag = DisposeBag()

    private var users = FollowingActivityManager.shared.orderedFollowing

    override func viewDidLoad() {
        super.viewDidLoad()

        collectionView.allowsFocus = false
        collectionView?.register(UINib(nibName: "FollowingCollectionViewCell", bundle: nil), forCellWithReuseIdentifier: "following")

        onFollowingActivityChangedReceiver.listen { [weak self] in
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.reloadUsers()
            }
        }.disposed(by: disposeBag)
    }

    private func reloadUsers() {
        users = FollowingActivityManager.shared.orderedFollowing
        collectionView?.reloadData()
    }

    override func prepare(for segue: UIStoryboardSegue, sender: Any?) {
        if let commentsViewController = segue.destination as? CommentsViewController, let user = sender as? User {
            let type = CommentsCoordinator.ListType.user(user)
            commentsViewController.coordinator = CommentsCoordinator(type: type)
        }
    }

    override func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        return users.count
    }

    override func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "following", for: indexPath) as! FollowingCollectionViewCell

        let user = users[indexPath.row]
        cell.user = user
        cell.activity = FollowingActivityManager.shared.activity(for: user)

        return cell
    }

    override func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        performSegue(withIdentifier: "user", sender: users[indexPath.row])
    }
}

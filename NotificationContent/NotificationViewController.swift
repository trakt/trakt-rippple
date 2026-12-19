//
//  NotificationViewController.swift
//  NotificationContent
//
//  Created by Kevin Cador on 16/12/2026.
//  Copyright © Trakt. All rights reserved.
//

import UIKit
import UserNotifications
import UserNotificationsUI

/// Draws the preview a comment notification expands into when it is long pressed.
final class NotificationViewController: UIViewController, UNNotificationContentExtension {
    private let previewView = CommentPreviewView()
    private let loadingIndicator = UIActivityIndicatorView(style: .medium)
    private var commentId: Int64?
    private var isShowingPreview = false

    override func viewDidLoad() {
        super.viewDidLoad()

        previewView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(previewView)
        loadingIndicator.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(loadingIndicator)
        NSLayoutConstraint.activate([
            previewView.topAnchor.constraint(equalTo: view.topAnchor),
            previewView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            previewView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            loadingIndicator.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            loadingIndicator.centerYAnchor.constraint(equalTo: view.centerYAnchor)
        ])

        view.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(handleTap(_:))))
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updatePreferredContentSize()
    }

    func didReceive(_ notification: UNNotification) {
        guard let commentNotification = CommentNotification(userInfo: notification.request.content.userInfo) else {
            showNothing()
            return
        }

        let commentId = commentNotification.commentId
        self.commentId = commentId
        loadingIndicator.startAnimating()

        Task { [weak self] in
            let preview = await CommentPreview.load(commentId: commentId)
            guard let self = self, self.commentId == commentId else { return }

            self.loadingIndicator.stopAnimating()
            guard let preview = preview else {
                self.showNothing()
                return
            }
            self.previewView.show(preview, kind: commentNotification.kind)
            self.isShowingPreview = true
            self.updatePreferredContentSize()
        }
    }

    /// Leaves the notification with its own text when there is no comment to show.
    private func showNothing() {
        loadingIndicator.stopAnimating()
        isShowingPreview = false
        preferredContentSize = CGSize(width: view.bounds.width, height: 1)
    }

    private func updatePreferredContentSize() {
        guard isShowingPreview else { return }

        let width = view.bounds.width
        let height = previewView.systemLayoutSizeFitting(CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
                                                         withHorizontalFittingPriority: .required,
                                                         verticalFittingPriority: .fittingSizeLevel).height
        let contentSize = CGSize(width: width, height: height.rounded(.up))
        if preferredContentSize != contentSize {
            preferredContentSize = contentSize
        }
    }

    /// A tap on hidden spoilers reveals them; anywhere else it opens the comment, as a tap on the notification does.
    @objc private func handleTap(_ tapGestureRecognizer: UITapGestureRecognizer) {
        if previewView.revealSpoilers(at: tapGestureRecognizer.location(in: previewView)) { return }
        extensionContext?.performNotificationDefaultAction()
    }
}

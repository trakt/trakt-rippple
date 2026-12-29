//
//  NotificationCenterViewController.swift
//  Rippple
//
//  Created by Kevin Cador on 22/04/2023.
//  Copyright © Trakt. All rights reserved.
//

import Kingfisher
import Receiver
import UIKit

final class NotificationCenterViewController: UITableViewController {
    enum Section: Hashable {
        case empty
        case day(Date)
    }

    enum Wrapper: Hashable {
        case empty(String, String, String, String)
        case header(Date)
        case notification(RipppleNotification)
    }

    private class NotificationCenterDiffibleDataSource: UITableViewDiffableDataSource<Section, Wrapper> {}

    private var headerDateFormatter: DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale.ripppleDisplay
        formatter.setLocalizedDateFormatFromTemplate("EEEE, MMM d")
        return formatter
    }

    private var dateFormatter: DateFormatter {
        let formatter = DateFormatter()
        formatter.timeStyle = .short
        formatter.dateStyle = .none
        return formatter
    }

    private lazy var dataSource = NotificationCenterDiffibleDataSource(tableView: tableView) { [weak self] tableView, _, wrapper in
        guard let self = self else { return nil }

        switch wrapper {
        case .notification(let notification):
            let cell = tableView.dequeueReusableCell(withIdentifier: "notification") as! NotificationCenterTableViewCell
            cell.title.text = notification.displayTitle
            cell.subtitle.text = notification.subtitle
            cell.body.text = notification.body
            cell.date.text = dateFormatter.string(from: notification.date)
            cell.showAvatar(of: notification.sender)
            cell.showArtwork(notification.image)
            return cell
        case .header(let date):
            let cell = tableView.dequeueReusableCell(withIdentifier: "header") as! ActivityHeaderTableViewCell

            cell.title.text = headerDateFormatter.string(from: date)

            let now = Calendar.current.date(bySettingHour: 0, minute: 0, second: 0, of: Date.now)!

            let diff = Calendar.current.dateComponents([.day],
                                                       from: now,
                                                       to: Calendar.current.date(bySettingHour: 0,
                                                                                 minute: 0,
                                                                                 second: 0,
                                                                                 of: date)!).day ?? 0
            if diff == 0 {
                cell.subtitle?.text = String(localized: "today")
            } else if diff == -1 {
                cell.subtitle?.text = String(localized: "yesterday")
            } else {
                cell.subtitle?.text = String(format: NSLocalizedString("%@ days ago", comment: ""), "\(abs(diff))")
            }

            return cell
        case .empty(let emoji, let title, let subtitle, let body):
            let cell = tableView.dequeueReusableCell(withIdentifier: "empty") as! EmptyTableViewCell
            cell.emoji.text = emoji
            cell.title.text = title
            cell.subtitle.text = subtitle
            cell.body.text = body
            cell.action.isHidden = true
            return cell
        }
    }

    private let disposeBag = DisposeBag()

    override func viewDidLoad() {
        super.viewDidLoad()

        // force an update of the notification center because the user asked to open it
        NotificationCenterManager.shared.update()

        dataSource.defaultRowAnimation = .fade

        tableView.register(UINib(nibName: "NotificationCenterTableViewCell", bundle: nil), forCellReuseIdentifier: "notification")
        tableView.register(UINib(nibName: "ActivityHeaderTableViewCell", bundle: nil), forCellReuseIdentifier: "header")
        tableView.register(UINib(nibName: "EmptyTableViewCell", bundle: nil), forCellReuseIdentifier: "empty")

        tableView.allowsFocus = false
        tableView.dataSource = dataSource
        tableView.delegate = self

        tableView.separatorStyle = .none

        onNotificationCenterChangedReceiver.listen { [weak self] notifications in
            guard let self = self else { return }
            self.reload(with: notifications)
        }.disposed(by: disposeBag)

        reload(with: NotificationCenterManager.shared.notifications)
    }

    deinit {
        NotificationCenterManager.shared.notificationsRead()
    }

    private func loadEmptyView() {
        var snapshot = NSDiffableDataSourceSnapshot<Section, Wrapper>()
        snapshot.appendSections([.empty])
        snapshot.appendItems([.empty("🔔",
                                     String(localized: "No Notifications"),
                                     String(localized: "There are currently no notifications to display"),
                                     String(localized: "When new notifications will arrive, you will be able to find them here later."))])
        dataSource.apply(snapshot, animatingDifferences: false, completion: nil)
    }

    private func reload(with notifications: [RipppleNotification]?) {
        guard let notifications = notifications else {
            loadEmptyView()
            return
        }

        var snapshot = NSDiffableDataSourceSnapshot<Section, Wrapper>()
        for notification in notifications.sorted(by: { $0.date > $1.date }) {
            let date = Calendar.current.date(bySettingHour: 0,
                                             minute: 0,
                                             second: 0,
                                             of: notification.date)!
            if let section = snapshot.sectionIdentifier(containingItem: .header(date)) {
                snapshot.appendItems([.notification(notification)], toSection: section)
            } else {
                snapshot.appendSections([.day(date)])
                snapshot.appendItems([.header(date), .notification(notification)])
            }
        }
        if snapshot.itemIdentifiers.isEmpty {
            loadEmptyView()
        } else {
            snapshot.reloadItems(snapshot.itemIdentifiers)
            dataSource.apply(snapshot, animatingDifferences: true, completion: nil)
        }
    }
}

extension NotificationCenterViewController {
    override func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard let firstIndexPath = tableView.indexPathForRow(at: CGPoint(x: 0.0,
                                                                         y: tableView.adjustedContentInset.top + tableView.contentOffset.y)) else { return }

        if tableView.contentOffset.y + tableView.adjustedContentInset.top == 0.0 {
            navigationItem.title = String(localized: "Notifications")
            return
        }

        guard let section = dataSource.sectionIdentifier(for: firstIndexPath.section) else { return }
        switch section {
        case .day(let date):
            navigationItem.title = headerDateFormatter.string(from: date)
        case .empty:
            return
        }
    }
}

extension NotificationCenterViewController {
    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard let item = dataSource.itemIdentifier(for: indexPath) else { return }
        guard case .notification(let notification) = item else { return }
        open(notification)
    }

    override func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath, point: CGPoint) -> UIContextMenuConfiguration? {
        guard case .notification(let notification) = dataSource.itemIdentifier(for: indexPath) else { return nil }
        let width = min(tableView.safeAreaLayoutGuide.layoutFrame.width - 32, 480)
        let date = dateFormatter.string(from: notification.date)
        return UIContextMenuConfiguration(identifier: notification.identifier as NSString, previewProvider: {
            NotificationPreviewViewController(notification: notification, date: date, width: width)
        }, actionProvider: nil)
    }

    override func tableView(_ tableView: UITableView,
                            willPerformPreviewActionForMenuWith configuration: UIContextMenuConfiguration,
                            animator: UIContextMenuInteractionCommitAnimating) {
        guard let identifier = configuration.identifier as? String,
              let notification = NotificationCenterManager.shared.notifications?.first(where: { $0.identifier == identifier }) else { return }
        animator.addCompletion { [weak self] in
            guard let self = self else { return }
            self.open(notification)
        }
    }

    private func open(_ notification: RipppleNotification) {
        if let link = notification.link, let url = URL(string: link) {
            DeeplinkManager.shared.registerDeeplink(url: url)
            if SessionManager.shared.isLoggedIn,
               DeeplinkManager.shared.shouldOpenDeeplink() {
                UIApplication.shared.switchToDeeplink()
            }
        }
        if let versionToCheck = notification.versionToCheck {
            UIApplication.shared.checkVersionNow(version: versionToCheck)
        }
    }

    override func tableView(_ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        guard let wrapper = dataSource.itemIdentifier(for: indexPath) else { return nil }
        switch wrapper {
        case .notification(let notification):
            let clear = UIContextualAction(style: .normal,
                                           title: String(localized: "Clear")) { _, _, boolValue in
                NotificationCenterManager.shared.delete(notification: notification)
                boolValue(true)
            }
            clear.image = UIImage(systemName: "xmark.circle.fill")
            clear.backgroundColor = UIColor.systemRed

            return UISwipeActionsConfiguration(actions: [clear])
        default:
            return nil
        }
    }
}

// MARK: - Preview

/// The notification as iOS shows it when it is long pressed: its text, then its art across the full width.
private final class NotificationPreviewViewController: UIViewController {
    private let notification: RipppleNotification
    private let date: String
    private var width: CGFloat
    private let content = UIStackView()

    init(notification: RipppleNotification, date: String, width: CGFloat) {
        self.notification = notification
        self.date = date
        self.width = width
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        return nil
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .ripppleViewBackground

        let title = label(notification.displayTitle, style: .headline)
        let date = label(date, style: .caption1)
        date.textColor = .secondaryLabel
        date.setContentHuggingPriority(.required, for: .horizontal)
        date.setContentCompressionResistancePriority(.required, for: .horizontal)

        let header = UIStackView(arrangedSubviews: [title, date])
        header.alignment = .firstBaseline
        header.spacing = 8

        let text = UIStackView(arrangedSubviews: [header])
        text.axis = .vertical
        text.spacing = 2
        if notification.subtitle.isEmpty == false {
            text.addArrangedSubview(label(notification.subtitle, style: .headline))
        }
        if notification.body.isEmpty == false {
            text.addArrangedSubview(label(notification.body, style: .body))
        }

        let details = UIStackView(arrangedSubviews: [text])
        details.alignment = .center
        details.spacing = 12
        details.isLayoutMarginsRelativeArrangement = true
        details.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16)

        content.addArrangedSubview(details)
        content.axis = .vertical
        content.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(content)
        NSLayoutConstraint.activate([content.topAnchor.constraint(equalTo: view.topAnchor),
                                     content.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                                     content.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                                     content.bottomAnchor.constraint(lessThanOrEqualTo: view.bottomAnchor)])

        if let avatarURL = notification.sender?.avatarURL {
            let avatar = UIImageView()
            avatar.contentMode = .scaleAspectFill
            avatar.clipsToBounds = true
            avatar.layer.cornerRadius = 19
            avatar.layer.borderWidth = 1
            avatar.layer.borderColor = UIColor.tertiarySystemFill.cgColor
            avatar.backgroundColor = .tertiarySystemFill
            avatar.widthAnchor.constraint(equalToConstant: 38).isActive = true
            avatar.heightAnchor.constraint(equalToConstant: 38).isActive = true
            details.insertArrangedSubview(avatar, at: 0)
            show(avatarURL, in: avatar, size: CGSize(width: 38, height: 38))
        }

        if let commentNotification = CommentNotification(notification: notification) {
            showCommentPreview(of: commentNotification)
        } else if let imageURL = notification.image.flatMap({ URL(string: $0) }) {
            let artwork = UIImageView()
            artwork.contentMode = .scaleAspectFill
            artwork.clipsToBounds = true
            artwork.backgroundColor = .tertiarySystemFill
            artwork.heightAnchor.constraint(equalTo: artwork.widthAnchor, multiplier: 9 / 16).isActive = true
            content.addArrangedSubview(artwork)
            show(imageURL, in: artwork, size: CGSize(width: width, height: width * 9 / 16))
        }

        fit()
    }

    /// iOS shows a preview wider than it allows at a smaller width and shrinks its height to match, which leaves no room for the text.
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard view.bounds.width > 0, view.bounds.width < width else { return }
        width = view.bounds.width
        fit()
    }

    /// The comment the notification is about, as the push itself previews it.
    private func showCommentPreview(of commentNotification: CommentNotification) {
        Task { [weak self] in
            let preview = await CommentPreview.load(commentId: commentNotification.commentId)
            guard let self = self, let preview = preview else { return }
            let previewView = CommentPreviewView()
            previewView.show(preview, kind: commentNotification.kind)
            self.content.addArrangedSubview(previewView)
            self.fit()
        }
    }

    private func show(_ imageURL: URL, in imageView: UIImageView, size: CGSize) {
        imageView.kf.setImage(with: imageURL,
                              options: ImagesManager.shared.options(adding: [.scaleFactor(traitCollection.displayScale),
                                                                             .processor(DownsamplingImageProcessor(size: size))])) { [weak self] result in
            guard let self = self,
                  case .failure(let error) = result,
                  error.isTaskCancelled == false,
                  error.isNotCurrentTask == false else { return }
            imageView.removeFromSuperview()
            self.fit()
        }
    }

    private func fit() {
        preferredContentSize = content.systemLayoutSizeFitting(CGSize(width: width, height: 0),
                                                               withHorizontalFittingPriority: .required,
                                                               verticalFittingPriority: .fittingSizeLevel)
    }

    private func label(_ text: String, style: UIFont.TextStyle) -> UILabel {
        let label = UILabel()
        label.text = text
        label.font = .preferredFont(forTextStyle: style)
        label.adjustsFontForContentSizeCategory = true
        label.numberOfLines = 0
        return label
    }
}

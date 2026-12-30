//
//  EpisodesToWatchViewController.swift
//  Rippple
//
//  Created by Kevin Cador on 26/12/2019.
//  Copyright © Trakt. All rights reserved.
//

import Receiver
import SafariServices
import UIKit

final class EpisodesToWatchViewController: UITableViewController {
    private enum ViewControllerSegue: String {
        case comments
        case details
        case seasons
        case hidden
        case settings
        case completed
        case dropped
    }

    private let disposeBag = DisposeBag()

    private let contextMenu = ContextMenuHelper()

    private var models = [MediaModel]()
    private var upcomingModels = [MediaModel]()
    private var searchQuery = ""
    private var searchResults = [MediaModel]()
    private var searchIsResolvingProgress = false
    private var searchGeneration = 0
    private var searchTask: _Concurrency.Task<Void, Never>?

    enum Section: Hashable {
        case stories
        case header
        case content(String?, Int?)
        case footer
    }

    enum Wrapper: Hashable {
        case content(MediaModel, String?) // media, group
        case subheader(String, String, String?, String?) // title, subtitle, source, group
        case anticipatedHeader(String, String)
        case header
        case footer
        case caughtUp
        case stories([MediaModel])
    }

    private class ToWatchTableViewDiffibleDataSource: UITableViewDiffableDataSource<Section, Wrapper> {
        override func tableView(_ tableView: UITableView, canEditRowAt indexPath: IndexPath) -> Bool {
            guard let wrapper = itemIdentifier(for: indexPath) else { return false }
            switch wrapper {
            case .content:
                return true
            default:
                return false
            }
        }
    }

    private lazy var dataSource = ToWatchTableViewDiffibleDataSource(tableView: tableView) { [weak self] tableView, _, wrapper in
        guard let self = self else { return nil }

        switch wrapper {
        case .content(let media, _):
            let cell = tableView.dequeueReusableCell(withIdentifier: "media") as! MediaTableViewCell
            cell.dimmedIfWatched = self.searchQuery.isEmpty == false && media.showProgressShow == nil
            cell.media = media
            cell.delegate = self
            return cell
        case .header:
            return tableView.dequeueReusableCell(withIdentifier: "empty")
        case .footer:
            let cell = tableView.dequeueReusableCell(withIdentifier: "footer") as! ToWatchFooterTableViewCell
            cell.mode = .episodes
            cell.linksMenu = self.linksMenu()
            return cell
        case .caughtUp:
            let cell = tableView.dequeueReusableCell(withIdentifier: "caughtUp") as! ToWatchCaughtUpTableViewCell
            cell.mode = .episodes
            return cell
        case .stories(let mediaModels):
            let cell = tableView.dequeueReusableCell(withIdentifier: "stories") as! ToWatchStoriesTableViewCell
            cell.mediaModels = mediaModels
            cell.presentingController = self
            return cell
        case .subheader(let title, let subtitle, let source, _):
            let cell = tableView.dequeueReusableCell(withIdentifier: "header") as! ActivityHeaderTableViewCell
            cell.title.text = title.emojiUnescapedString
            cell.subtitle?.text = subtitle

            cell.chevron?.isHidden = self.link(forSource: source) == nil
            return cell
        case .anticipatedHeader(let title, let action):
            let cell = tableView.dequeueReusableCell(withIdentifier: "header") as! ActivityHeaderTableViewCell
            cell.title.text = title.emojiUnescapedString
            cell.subtitle?.text = ""
            cell.delegate = self

            var configuration = UIButton.Configuration.borderless()
            configuration.title = action
            configuration.titleAlignment = .trailing
            configuration.baseForegroundColor = UIColor(asset: .globalTint)
            configuration.buttonSize = .mini

            cell.button?.configuration = configuration
            cell.button?.preferredBehavioralStyle = .pad
            cell.button?.isPointerInteractionEnabled = true

            return cell
        }
    }

    private func updateSnapshot(animatingDifferences: Bool) {
        var snapshot = NSDiffableDataSourceSnapshot<Section, Wrapper>()

        if searchQuery.isEmpty == false {
            snapshot.appendSections([Section.content(nil, nil)])
            snapshot.appendItems(searchResults.map { .content($0, nil) }, toSection: Section.content(nil, nil))
            applySearchSnapshot(snapshot, animated: animatingDifferences)
            return
        }

        contentUnavailableConfiguration = nil
        // Nothing is cached right after a login: only the empty state shows until the first fetch lands.
        let isFirstLoad = models.isEmpty && EpisodeToWatchManager.shared.isFirstLoad
        let statsEnabled = isFirstLoad == false && UserDefaults.standard.bool(forKey: "EpisodeToWatchSettings.stats")
        snapshot.appendSections([Section.stories, Section.header, Section.content(nil, nil), Section.footer])

        if isFirstLoad == false, UserDefaults.standard.bool(forKey: "EpisodeToWatchSettings.upcoming"), upcomingModels.isEmpty == false {
            snapshot.appendItems([Wrapper.anticipatedHeader(UpcomingLabelManager.shared.label, String(localized: "See more")),
                                  Wrapper.stories(upcomingModels)], toSection: Section.stories)
        }

        if models.isEmpty {
            snapshot.appendItems(statsEnabled ? [.caughtUp, .footer] : [.caughtUp], toSection: Section.footer)
        } else if let allShowsInList = EpisodeToWatchManager.shared.displayedShowsInList,
                  EpisodeToWatchGroupMode.currentValue() == .byLists {
            let hideDuplicates = EpisodeToWatchSettings.shared.hideDuplicates
            var includedShows = Set<Show>()
            for showsInList in allShowsInList.sorted(by: { $0.order < $1.order }) {
                let section = Section.content(showsInList.name, showsInList.order)
                let items = models.filter {
                    showsInList.shows.contains($0.show!)
                        && (hideDuplicates == false || includedShows.contains($0.show!) == false)
                }
                if hideDuplicates {
                    includedShows.formUnion(showsInList.shows)
                }
                if items.isEmpty { continue }
                snapshot.insertSections([section], beforeSection: Section.footer)
                snapshot.appendItems([Wrapper.subheader(showsInList.displayName, String(format: NSLocalizedString("%@ behind", comment: ""), "\(episodeCount(in: items))"), showsInList.sourceIdentifier, showsInList.rowIdentifier)], toSection: section)
                snapshot.appendItems(items.removingDuplicates().map { .content($0, showsInList.rowIdentifier) }.removingDuplicates(),
                                     toSection: section)
            }
            if statsEnabled {
                snapshot.appendItems([.footer], toSection: Section.footer)
            }
        } else {
            var remainingModels = models
            if let allShowsInList = EpisodeToWatchManager.shared.displayedShowsInList,
               let pinned = allShowsInList.first(where: { $0.name == "Pinned" && $0.order == 0 }) {
                let section = Section.content(pinned.name, pinned.order)
                let items = models.filter { pinned.shows.contains($0.show!) }
                if items.isEmpty == false {
                    snapshot.insertSections([section], afterSection: Section.header)
                    snapshot.appendItems([Wrapper.subheader(pinned.displayName, String(format: NSLocalizedString("%@ behind", comment: ""), "\(episodeCount(in: items))"), pinned.sourceIdentifier, pinned.rowIdentifier)], toSection: section)
                    snapshot.appendItems(items.removingDuplicates().map { .content($0, pinned.rowIdentifier) }.removingDuplicates(),
                                         toSection: section)
                    if EpisodeToWatchSettings.shared.hideDuplicates {
                        remainingModels = models.filter { pinned.shows.contains($0.show!) == false }
                    }
                    if remainingModels.isEmpty == false {
                        snapshot.appendItems([Wrapper.subheader(String(localized: "Up Next"), String(format: NSLocalizedString("%@ behind", comment: ""), "\(episodeCount(in: remainingModels))"), nil, nil)], toSection: section)
                    }
                }
            }
            snapshot.appendItems(remainingModels.map { .content($0, nil) }.removingDuplicates(), toSection: Section.content(nil, nil))
            if statsEnabled {
                snapshot.appendItems([.footer], toSection: Section.footer)
            }
        }

        reconfigureChangedRows(in: &snapshot)
        dataSource.apply(snapshot, animatingDifferences: animatingDifferences)
    }

    /// A row keeps its identity while its show and next episode stay the same, so a new "N behind" alone would not redraw it.
    private func reconfigureChangedRows(in snapshot: inout NSDiffableDataSourceSnapshot<Section, Wrapper>) {
        var currentRows = [Wrapper: Wrapper]()
        for row in dataSource.snapshot().itemIdentifiers {
            currentRows[row] = row
        }
        let changedRows = snapshot.itemIdentifiers.filter { row in
            guard case .content(.showProgress(_, let progress), _) = row,
                  let currentRow = currentRows[row],
                  case .content(.showProgress(_, let currentProgress), _) = currentRow else { return false }
            return !progress.hasSameDisplayedProgress(as: currentProgress)
        }
        if !changedRows.isEmpty {
            snapshot.reconfigureItems(changedRows)
        }
    }

    private func applySearchSnapshot(_ snapshot: NSDiffableDataSourceSnapshot<Section, Wrapper>, animated: Bool) {
        let updates = {
            self.dataSource.apply(snapshot, animatingDifferences: false)
            self.updateSearchEmptyState()
        }
        guard animated else {
            updates()
            return
        }

        UIView.transition(with: tableView,
                          duration: 0.2,
                          options: [.transitionCrossDissolve, .beginFromCurrentState, .allowUserInteraction],
                          animations: updates)
    }

    private func episodeCount(in models: [MediaModel]) -> Int {
        return models.reduce(into: 0) { count, model in
            guard case .showProgress(_, let progress) = model else { return }
            if progress.toRewatchCount > 0 {
                count += progress.toRewatchCount
            } else {
                count += max(1, progress.behind)
            }
        }
    }

    private func updateSearchEmptyState() {
        if searchIsResolvingProgress, searchResults.isEmpty {
            var configuration = UIContentUnavailableConfiguration.loading()
            configuration.text = String(localized: "Loading...")
            contentUnavailableConfiguration = configuration
            return
        }

        guard searchQuery.isEmpty == false,
              searchIsResolvingProgress == false,
              searchResults.isEmpty else {
            contentUnavailableConfiguration = nil
            return
        }

        let query = searchQuery
        var configuration = UIContentUnavailableConfiguration.search()
        configuration.text = String(localized: "No matches found")
        configuration.secondaryText = String(format: NSLocalizedString("There are no local matches for “%@”.", comment: ""), "\(query)")
        configuration.button = .plain()
        configuration.button.title = String(localized: "Continue Search Online")
        configuration.buttonProperties.primaryAction = UIAction { [weak self] _ in
            guard let self = self else { return }
            (self.parent as? ToWatchViewController)?.continueSearch(for: query)
        }
        contentUnavailableConfiguration = configuration
    }

    private func beginSearch(for query: String, animatingDifferences: Bool) {
        searchGeneration += 1
        let generation = searchGeneration
        searchTask?.cancel()
        searchTask = nil

        guard query.isEmpty == false else {
            searchResults = []
            searchIsResolvingProgress = false
            DispatchQueue.main.asyncDeduped(target: self, after: 0) {}
            updateSnapshot(animatingDifferences: animatingDifferences)
            return
        }

        DispatchQueue.main.asyncDeduped(target: self, after: 0.25) { [weak self] in
            guard let self = self,
                  self.searchGeneration == generation,
                  self.searchQuery == query else { return }
            self.searchResults = []
            self.searchIsResolvingProgress = true
            self.updateSnapshot(animatingDifferences: false)
            self.searchTask = _Concurrency.Task(priority: .userInitiated) { [weak self] in
                let results = await ToWatchSearchManager.shared.searchShows(for: query, limit: 10)

                guard let self = self,
                      _Concurrency.Task.isCancelled == false,
                      self.searchGeneration == generation,
                      self.searchQuery == query else { return }
                self.searchResults = results
                self.searchIsResolvingProgress = false
                self.searchTask = nil
                self.updateSnapshot(animatingDifferences: true)
            }
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        tableView.allowsFocus = false
        tableView.keyboardDismissMode = .onDrag
        tableView.separatorStyle = .none
        tableView.register(UINib(nibName: "MediaTableViewCell", bundle: nil), forCellReuseIdentifier: "media")
        tableView.register(UINib(nibName: "ToWatchCalendarTableViewCell", bundle: nil), forCellReuseIdentifier: "calendar")
        tableView.register(UINib(nibName: "ToWatchFooterTableViewCell", bundle: nil), forCellReuseIdentifier: "footer")
        tableView.register(ToWatchCaughtUpTableViewCell.self, forCellReuseIdentifier: "caughtUp")
        tableView.register(UINib(nibName: "ToWatchStoriesTableViewCell", bundle: nil), forCellReuseIdentifier: "stories")
        tableView.register(UINib(nibName: "ActivityHeaderTableViewCell", bundle: nil), forCellReuseIdentifier: "header")
        dataSource.defaultRowAnimation = .fade
        tableView.dataSource = dataSource
        tableView.delegate = self

        var snapshot = NSDiffableDataSourceSnapshot<Section, Wrapper>()
        snapshot.appendSections([Section.stories, Section.header, Section.content(nil, nil), Section.footer])
        dataSource.apply(snapshot, animatingDifferences: false)

        calendarDataUpdatedReceiver.listen { [weak self] calendarData in
            guard let self = self else { return }
            DispatchQueue.main.async {
                self.upcomingModels = calendarData.nextEpisodesWithBingeableFinales
                if self.searchQuery.isEmpty {
                    self.updateSnapshot(animatingDifferences: false)
                }
            }
        }.disposed(by: disposeBag)

        episodeToWatchStatsEnabledReceiver.listen { [weak self] _ in
            guard let self = self else { return }
            DispatchQueue.main.async {
                if self.searchQuery.isEmpty {
                    self.updateSnapshot(animatingDifferences: false)
                }
            }
        }.disposed(by: disposeBag)

        upcomingLabelUpdatedReceiver.listen { [weak self] _ in
            guard let self = self else { return }
            DispatchQueue.main.async {
                if self.searchQuery.isEmpty {
                    self.updateSnapshot(animatingDifferences: false)
                }
            }
        }.disposed(by: disposeBag)

        var animate = false
        let showModels: ([MediaModel]) -> Void = { [weak self] models in
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                // Switching to or from the empty state swaps the whole screen, which reads better as a cut.
                let involvesEmptyState = self.models.isEmpty || models.isEmpty
                self.models = models
                if self.searchQuery.isEmpty {
                    self.updateSnapshot(animatingDifferences: animate && involvesEmptyState == false)
                    animate = true
                }
            }
        }
        onEpisodeToWatchChangedReceiver.listen(to: showModels).disposed(by: disposeBag)
        onEpisodeToWatchPreviewChangedReceiver.listen(to: showModels).disposed(by: disposeBag)

        #if !targetEnvironment(macCatalyst)
        refreshControl = UIRefreshControl()
        #endif
        refreshControl?.addTarget(self, action: #selector(refresh(_:)), for: .valueChanged)

        onEpisodeToWatchStatusChangedReceiver.listen { [weak self] status in
            guard let self = self else { return }
            DispatchQueue.main.async {
                switch status {
                case .loading:
                    break
                case .content:
                    self.refreshControl?.endRefreshing()
                }
            }
        }.disposed(by: disposeBag)

        commandReceiver.listen { [weak self] keyCommand in
            guard let self = self else { return }
            if keyCommand.input == "R", keyCommand.modifierFlags == .command {
                self.refresh(self.refreshControl as Any)
            }
        }.disposed(by: disposeBag)

        toWatchTitlesReceiver.listen { [weak self] _ in
            guard let self = self else { return }
            var snapshot = self.dataSource.snapshot()
            for identifiers in snapshot.sectionIdentifiers {
                switch identifiers {
                case .content:
                    snapshot.reloadSections([identifiers])
                default:
                    continue
                }
            }
            self.dataSource.apply(snapshot)
        }.disposed(by: disposeBag)
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(refreshEpisodes(_:)) { return true }
        return false
    }

    @objc private func refreshEpisodes(_ sender: UIKeyCommand) {
        refresh(refreshControl as Any)
    }

    @objc func refresh(_ sender: Any) {
        EpisodeToWatchManager.shared.forcedUserRefresh()
    }

    deinit {
        searchTask?.cancel()
    }

    override func prepare(for segue: UIStoryboardSegue, sender: Any?) {
        if let commentsViewController = segue.destination as? CommentsViewController,
           let media = sender as? MediaModel {
            commentsViewController.coordinator = CommentsCoordinator(type: CommentsCoordinator.ListType.media(media))
        } else if let commentsViewController = segue.destination as? CommentsViewController,
                  let show = sender as? Show {
            commentsViewController.coordinator = CommentsCoordinator(type: CommentsCoordinator.ListType.media(.show(show)))
        } else if let mediaViewController = segue.destination as? MediaViewController,
                  let media = sender as? MediaModel {
            mediaViewController.media = media
        } else if let seasonsViewController = segue.destination as? SeasonsViewController {
            if let show = sender as? Show {
                seasonsViewController.show = show
            } else {
                fatalError()
            }
        }
    }
}

extension EpisodesToWatchViewController {
    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard let wrapper = dataSource.itemIdentifier(for: indexPath) else { return }
        switch wrapper {
        case .content(let media, _):
            if let show = media.showProgressShow {
                guard let episode = media.showProgressEpisode else {
                    performSegue(withIdentifier: ViewControllerSegue.seasons.rawValue, sender: show)
                    return
                }
                performSegue(withIdentifier: ViewControllerSegue.details.rawValue,
                             sender: MediaModel.episode(episode, show))
            } else {
                performSegue(withIdentifier: ViewControllerSegue.details.rawValue, sender: media)
            }
        case .subheader(_, _, let source, _):
            link(forSource: source)?.open(from: self)
        case .anticipatedHeader(let title, _):
            if UpcomingLabelManager.shared.isToggleableLabel(title.emojiUnescapedString) {
                UpcomingLabelManager.shared.toggleLabel()
            }
        default:
            break
        }
    }

    override func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath, point: CGPoint) -> UIContextMenuConfiguration? {
        guard let cell = tableView.cellForRow(at: indexPath) as? MediaTableViewCell else {
            return nil
        }

        contextMenu.cell = cell
        contextMenu.controller = self

        return UIContextMenuConfiguration(identifier: nil, previewProvider: {
            self.contextMenu.previewViewController
        }, actionProvider: { _ in
            self.contextMenu.menu
        })
    }

    override func tableView(_ tableView: UITableView, previewForHighlightingContextMenuWithConfiguration configuration: UIContextMenuConfiguration) -> UITargetedPreview? {
        guard let poster = contextMenu.previewView else { return nil }
        return UITargetedPreview(view: poster, parameters: UIPreviewParameters())
    }

    override func tableView(_ tableView: UITableView, previewForDismissingContextMenuWithConfiguration configuration: UIContextMenuConfiguration) -> UITargetedPreview? {
        guard let poster = contextMenu.previewView else { return nil }
        return UITargetedPreview(view: poster, parameters: UIPreviewParameters())
    }

    override func tableView(_ tableView: UITableView, willPerformPreviewActionForMenuWith configuration: UIContextMenuConfiguration, animator: UIContextMenuInteractionCommitAnimating) {
        guard let controller = contextMenu.commitViewController else { return }
        navigationController?.show(controller, sender: self)
    }

    override func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
        guard let wrapper = dataSource.itemIdentifier(for: indexPath) else { return 100 }
        switch wrapper {
        case .content:
            return UITableView.automaticDimension
        case .header:
            return (tableView.frame.size.height * 0.7) - 100
        case .footer:
            return UITableView.automaticDimension
        case .caughtUp:
            // Fills what is left of the screen so the empty state floats in the middle of it, above the stats card if any.
            let insets = tableView.adjustedContentInset
            let statsHeight: CGFloat = dataSource.snapshot().indexOfItem(.footer) == nil ? 0 : 200
            let aboveHeight = (0..<indexPath.section).reduce(CGFloat(0)) { $0 + tableView.rect(forSection: $1).height }
            let fittingHeight = ToWatchCaughtUpTableViewCell.fittingHeight(for: .episodes,
                                                                           width: tableView.bounds.width,
                                                                           traitCollection: tableView.traitCollection)
            return max(300, fittingHeight, tableView.bounds.height - insets.top - insets.bottom - aboveHeight - statsHeight)
        case .stories:
            return 135
        case .subheader, .anticipatedHeader:
            return UITableView.automaticDimension
        }
    }

    override func tableView(_ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        guard let wrapper = dataSource.itemIdentifier(for: indexPath) else { return nil }
        switch wrapper {
        case .content(let media, _):
            guard let show = media.showProgressShow else { return nil }

            guard let episode = media.showProgressEpisode else {
                return UISwipeActionsConfiguration(actions: [])
            }

            let media = MediaModel.episode(episode, show)

            return media.trailingSwipeActions(for: self)
        default:
            return nil
        }
    }

    override func tableView(_ tableView: UITableView, leadingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        guard let wrapper = dataSource.itemIdentifier(for: indexPath) else { return nil }
        switch wrapper {
        case .content(let media, _):
            guard let show = media.showProgressShow else { return nil }

            let episodes = UIContextualAction(style: .normal,
                                              title: String(localized: "Episodes")) { _, _, boolValue in
                self.performSegue(withIdentifier: ViewControllerSegue.seasons.rawValue, sender: show)
                boolValue(true)
            }
            episodes.image = UIImage(systemName: "list.bullet.circle.fill")
            episodes.backgroundColor = UIColor(resource: .ripppleGray).lighter()

            let hide = UIContextualAction(style: .normal,
                                          title: String(localized: "Hide")) { _, _, boolValue in
                media.hide(from: .progressWatched)
                boolValue(true)
            }
            hide.image = UIImage(systemName: "eye.slash.circle.fill")
            hide.backgroundColor = UIColor(resource: .ripppleGray).darker()

            let drop = UIContextualAction(style: .normal,
                                          title: String(localized: "Drop")) { _, _, boolValue in
                media.show?.drop()
                boolValue(true)
            }
            drop.image = UIImage(systemName: "minus.circle.fill")
            drop.backgroundColor = UIColor(resource: .ripppleGray).darker().darker()

            var pin: UIContextualAction
            if show.isPinned {
                pin = UIContextualAction(style: .normal,
                                         title: String(localized: "Unpin")) { _, _, boolValue in
                    show.unpin()
                    boolValue(true)
                }
                pin.image = UIImage(systemName: "pin.circle.fill")
                pin.backgroundColor = UIColor(resource: .ripppleGray)
            } else {
                pin = UIContextualAction(style: .normal,
                                         title: String(localized: "Pin")) { _, _, boolValue in
                    show.pin()
                    boolValue(true)
                }
                pin.image = UIImage(systemName: "pin.circle.fill")
                pin.backgroundColor = UIColor(resource: .ripppleGray)
            }

            return UISwipeActionsConfiguration(actions: [episodes, pin, hide, drop])
        default:
            return nil
        }
    }
}

// MARK: - Links to the To Watch sources

extension EpisodesToWatchViewController {
    private func link(forSource source: String?) -> ToWatchLink? {
        switch source {
        case "pinned":
            return .pinnedShows
        case "watched":
            return .watchedShows
        case "watchlist":
            return .watchlist(.shows)
        case "favorites":
            return .favorites(.shows)
        case "collection":
            return .library(.shows)
        case nil:
            return nil
        default:
            guard let otherList = EpisodeToWatchSettings.shared.otherLists.first(where: { $0.id == source }) else { return nil }
            return ToWatchLink(list: otherList.list, smartSearch: otherList.smartSearch)
        }
    }

    /// Built when the menu opens, so it follows the To Watch configuration without reloading the card.
    private func linksMenu() -> UIMenu {
        UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] completion in
            guard let self = self else {
                completion([])
                return
            }
            completion(self.linksMenuElements())
        }])
    }

    private func linksMenuElements() -> [UIMenuElement] {
        let settings = EpisodeToWatchSettings.shared
        var links = [ToWatchLink.pinnedShows]
        if settings.watched {
            links.append(.watchedShows)
        }
        if settings.watchlist {
            links.append(.watchlist(.shows))
        }
        if settings.recommended {
            links.append(.favorites(.shows))
        }
        if settings.collected {
            links.append(.library(.shows))
        }
        links += settings.otherLists.sorted { $0.rank < $1.rank }
            .filter { $0.enabled }
            .compactMap { ToWatchLink(list: $0.list, smartSearch: $0.smartSearch) }
        let excludedShows = [segueAction(title: String(localized: "Hidden from Progress"), imageName: "eye.slash", segue: .hidden),
                             segueAction(title: String(localized: "Completed Shows"), imageName: "checkmark.circle", segue: .completed),
                             segueAction(title: String(localized: "Dropped Shows"), imageName: "minus.circle", segue: .dropped)]
        let configuration = segueAction(title: String(localized: "Configuration"), imageName: "slider.horizontal.3", segue: .settings)
        return [UIMenu(options: .displayInline, children: links.map { $0.action(from: self) }),
                UIMenu(options: .displayInline, children: excludedShows),
                UIMenu(options: .displayInline, children: [configuration])]
    }

    private func segueAction(title: String, imageName: String, segue: ViewControllerSegue) -> UIAction {
        UIAction(title: title, image: UIImage(systemName: imageName)) { [weak self] _ in
            guard let self = self else { return }
            self.performSegue(withIdentifier: segue.rawValue, sender: nil)
        }
    }
}

extension EpisodesToWatchViewController: MediaTableViewCellDelegate {
    func cell(_ cell: MediaTableViewCell, action: MediaTableViewCell.Action) {
        guard let index = tableView.indexPath(for: cell) else { return }
        guard let wrapper = dataSource.itemIdentifier(for: index) else { return }

        switch wrapper {
        case .content(let media, _):
            if action == .details,
               let show = media.show {
                performSegue(withIdentifier: ViewControllerSegue.details.rawValue, sender: MediaModel.show(show))
            }
        default:
            break
        }
    }
}

extension EpisodesToWatchViewController: ActivityHeaderTableViewCellDelegate {
    func action(for cell: ActivityHeaderTableViewCell) {
        performSegue(withIdentifier: "calendar", sender: nil)
    }
}

extension EpisodesToWatchViewController: ToWatchSearchable {
    func updateSearchQuery(_ query: String) {
        guard query != searchQuery else { return }
        searchQuery = query
        beginSearch(for: query, animatingDifferences: true)
    }
}

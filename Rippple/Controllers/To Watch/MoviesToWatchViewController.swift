//
//  MoviesToWatchViewController.swift
//  Rippple
//
//  Created by Kevin Cador on 26/12/2019.
//  Copyright © Trakt. All rights reserved.
//

import Receiver
import SafariServices
import UIKit

final class MoviesToWatchViewController: UITableViewController {
    private enum ViewControllerSegue: String {
        case comments
        case details
        case settings
    }

    private let disposeBag = DisposeBag()

    private let contextMenu = ContextMenuHelper()

    private var models = [MediaModel]()
    private var upcomingModels = [MediaModel]()
    private var searchQuery = ""
    private var searchResults = [MediaModel]()
    private var searchIsLoading = false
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
            let isSearchResult = self.searchQuery.isEmpty == false
            cell.dimmedIfWatched = isSearchResult
            cell.toWatchMode = isSearchResult == false // set this before setting the media!!
            cell.note = nil
            cell.media = media
            if isSearchResult == false {
                cell.note = media.movie.flatMap { MovieToWatchManager.shared.releaseLabel(for: $0) }
            }
            cell.notesButton?.isUserInteractionEnabled = false
            cell.notesButton?.toolTip = nil
            cell.delegate = self
            return cell
        case .header:
            return tableView.dequeueReusableCell(withIdentifier: "empty")
        case .footer:
            let cell = tableView.dequeueReusableCell(withIdentifier: "footer") as! ToWatchFooterTableViewCell
            cell.mode = .movies
            cell.linksMenu = self.linksMenu()
            return cell
        case .caughtUp:
            let cell = tableView.dequeueReusableCell(withIdentifier: "caughtUp") as! ToWatchCaughtUpTableViewCell
            cell.mode = .movies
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
        let isFirstLoad = models.isEmpty && MovieToWatchManager.shared.isFirstLoad
        let statsEnabled = isFirstLoad == false && UserDefaults.standard.bool(forKey: "MovieToWatchSettings.stats")
        snapshot.appendSections([Section.stories, Section.header, Section.content(nil, nil), Section.footer])

        if isFirstLoad == false, UserDefaults.standard.bool(forKey: "MovieToWatchSettings.upcoming"), upcomingModels.isEmpty == false {
            snapshot.appendItems([Wrapper.anticipatedHeader(UpcomingLabelManager.shared.label, String(localized: "See more")),
                                  Wrapper.stories(upcomingModels)], toSection: Section.stories)
        }

        if models.isEmpty {
            snapshot.appendItems(statsEnabled ? [.caughtUp, .footer] : [.caughtUp], toSection: Section.footer)
        } else if let allMoviesInList = MovieToWatchManager.shared.moviesInList,
                  MovieToWatchGroupMode.currentValue() == .byLists {
            let hideDuplicates = MovieToWatchSettings.shared.hideDuplicates
            var includedMovies = Set<Movie>()
            for moviesInList in allMoviesInList.sorted(by: { $0.order < $1.order }) {
                let section = Section.content(moviesInList.name, moviesInList.order)
                let items = models.filter {
                    moviesInList.shows.contains($0.movie!)
                        && (hideDuplicates == false || includedMovies.contains($0.movie!) == false)
                }
                if hideDuplicates {
                    includedMovies.formUnion(moviesInList.shows)
                }
                if items.isEmpty { continue }
                snapshot.insertSections([section], beforeSection: Section.footer)
                snapshot.appendItems([Wrapper.subheader(moviesInList.displayName, items.count > 1 ? String(format: NSLocalizedString("%@ movies", comment: ""), "\(items.count)") : String(format: NSLocalizedString("%@ movie", comment: ""), "\(items.count)"), moviesInList.sourceIdentifier, moviesInList.rowIdentifier)], toSection: section)
                snapshot.appendItems(items.removingDuplicates().map { .content($0, moviesInList.rowIdentifier) }.removingDuplicates(),
                                     toSection: section)
            }
            if statsEnabled {
                snapshot.appendItems([.footer], toSection: Section.footer)
            }
        } else {
            var remainingModels = models
            if let moviesInList = MovieToWatchManager.shared.moviesInList,
               let pinned = moviesInList.first(where: { $0.name == "Pinned" && $0.order == 0 }) {
                let section = Section.content(pinned.name, pinned.order)
                let items = models.filter { pinned.shows.contains($0.movie!) }
                if items.isEmpty == false {
                    snapshot.insertSections([section], afterSection: Section.header)
                    snapshot.appendItems([Wrapper.subheader(pinned.displayName, items.count > 1 ? String(format: NSLocalizedString("%@ movies", comment: ""), "\(items.count)") : String(format: NSLocalizedString("%@ movie", comment: ""), "\(items.count)"), pinned.sourceIdentifier, pinned.rowIdentifier)], toSection: section)
                    snapshot.appendItems(items.removingDuplicates().map { .content($0, pinned.rowIdentifier) }.removingDuplicates(),
                                         toSection: section)
                    if MovieToWatchSettings.shared.hideDuplicates {
                        remainingModels = models.filter { pinned.shows.contains($0.movie!) == false }
                    }
                    if remainingModels.isEmpty == false {
                        snapshot.appendItems([Wrapper.subheader(String(localized: "To Watch"), remainingModels.count > 1 ? String(format: NSLocalizedString("%@ movies", comment: ""), "\(remainingModels.count)") : String(format: NSLocalizedString("%@ movie", comment: ""), "\(remainingModels.count)"), nil, nil)], toSection: section)
                    }
                }
            }
            snapshot.appendItems(remainingModels.map { .content($0, nil) }.removingDuplicates(), toSection: Section.content(nil, nil))
            if statsEnabled {
                snapshot.appendItems([.footer], toSection: Section.footer)
            }
        }

        dataSource.apply(snapshot, animatingDifferences: animatingDifferences)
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

    private func updateSearchEmptyState() {
        if searchIsLoading, searchResults.isEmpty {
            var configuration = UIContentUnavailableConfiguration.loading()
            configuration.text = String(localized: "Loading...")
            contentUnavailableConfiguration = configuration
            return
        }

        guard searchQuery.isEmpty == false,
              searchIsLoading == false,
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
            searchIsLoading = false
            DispatchQueue.main.asyncDeduped(target: self, after: 0) {}
            updateSnapshot(animatingDifferences: animatingDifferences)
            return
        }

        DispatchQueue.main.asyncDeduped(target: self, after: 0.25) { [weak self] in
            guard let self = self,
                  self.searchGeneration == generation,
                  self.searchQuery == query else { return }
            self.searchResults = []
            self.searchIsLoading = true
            self.updateSnapshot(animatingDifferences: false)
            self.searchTask = _Concurrency.Task(priority: .userInitiated) { [weak self] in
                let results = await ToWatchSearchManager.shared.searchMovies(for: query, limit: 20)

                guard let self = self,
                      _Concurrency.Task.isCancelled == false,
                      self.searchGeneration == generation,
                      self.searchQuery == query else { return }
                self.searchResults = results
                self.searchIsLoading = false
                self.searchTask = nil
                self.updateSnapshot(animatingDifferences: true)
            }
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        tableView.allowsFocus = false
        tableView.keyboardDismissMode = .onDrag
        tableView.register(UINib(nibName: "MediaTableViewCell", bundle: nil), forCellReuseIdentifier: "media")
        tableView.register(UINib(nibName: "ToWatchStoriesTableViewCell", bundle: nil), forCellReuseIdentifier: "stories")
        tableView.register(UINib(nibName: "ToWatchFooterTableViewCell", bundle: nil), forCellReuseIdentifier: "footer")
        tableView.register(ToWatchCaughtUpTableViewCell.self, forCellReuseIdentifier: "caughtUp")
        tableView.register(UINib(nibName: "ActivityHeaderTableViewCell", bundle: nil), forCellReuseIdentifier: "header")
        dataSource.defaultRowAnimation = .fade
        tableView.dataSource = dataSource
        tableView.delegate = self
        tableView.separatorStyle = .none

        var snapshot = NSDiffableDataSourceSnapshot<Section, Wrapper>()
        snapshot.appendSections([Section.stories, Section.header, Section.content(nil, nil), Section.footer])
        dataSource.apply(snapshot, animatingDifferences: false)

        nextMoviesReceiver.listen { [weak self] movies in
            guard let self = self else { return }
            DispatchQueue.main.async {
                self.upcomingModels = movies
                if self.searchQuery.isEmpty {
                    self.updateSnapshot(animatingDifferences: false)
                }
            }
        }.disposed(by: disposeBag)

        movieToWatchStatsEnabledReceiver.listen { [weak self] _ in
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
        onMovieToWatchChangedReceiver.listen { [weak self] models in
            guard let self = self else { return }
            DispatchQueue.main.async {
                // Switching to or from the empty state swaps the whole screen, which reads better as a cut.
                let involvesEmptyState = self.models.isEmpty || models.isEmpty
                self.models = models
                if self.searchQuery.isEmpty {
                    self.updateSnapshot(animatingDifferences: animate && involvesEmptyState == false)
                    animate = true
                }
            }
        }.disposed(by: disposeBag)

        #if !targetEnvironment(macCatalyst)
        refreshControl = UIRefreshControl()
        #endif
        refreshControl?.addTarget(self, action: #selector(refresh(_:)), for: .valueChanged)

        onMovieToWatchStatusChangedReceiver.listen { [weak self] status in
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
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(refreshMovies(_:)) { return true }
        return false
    }

    @objc private func refreshMovies(_ sender: UIKeyCommand) {
        refresh(refreshControl as Any)
    }

    @objc func refresh(_ sender: Any) {
        MovieToWatchManager.shared.forcedUserRefresh()
    }

    deinit {
        searchTask?.cancel()
    }

    override func prepare(for segue: UIStoryboardSegue, sender: Any?) {
        if let commentsViewController = segue.destination as? CommentsViewController, let media = sender as? MediaModel {
            commentsViewController.coordinator = CommentsCoordinator(type: CommentsCoordinator.ListType.media(media))
        } else if let mediaViewController = segue.destination as? MediaViewController,
                  let media = sender as? MediaModel {
            mediaViewController.media = media
        }
    }
}

extension MoviesToWatchViewController {
    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard let wrapper = dataSource.itemIdentifier(for: indexPath) else { return }
        switch wrapper {
        case .content(let media, _):
            performSegue(withIdentifier: ViewControllerSegue.details.rawValue,
                         sender: media.movie!.mediaModel)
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
            let fittingHeight = ToWatchCaughtUpTableViewCell.fittingHeight(for: .movies,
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
            return media.trailingSwipeActions(for: self)
        default:
            return nil
        }
    }

    override func tableView(_ tableView: UITableView, leadingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        guard let wrapper = dataSource.itemIdentifier(for: indexPath) else { return nil }
        switch wrapper {
        case .content(let media, _):
            guard let movie = media.movie else { return nil }

            var pin: UIContextualAction
            if movie.isPinned {
                pin = UIContextualAction(style: .normal,
                                         title: String(localized: "Unpin")) { _, _, boolValue in
                    movie.unpin()
                    boolValue(true)
                }
                pin.image = UIImage(systemName: "pin.circle.fill")
                pin.backgroundColor = UIColor(resource: .ripppleGray)
            } else {
                pin = UIContextualAction(style: .normal,
                                         title: String(localized: "Pin")) { _, _, boolValue in
                    movie.pin()
                    boolValue(true)
                }
                pin.image = UIImage(systemName: "pin.circle.fill")
                pin.backgroundColor = UIColor(resource: .ripppleGray)
            }

            return UISwipeActionsConfiguration(actions: [pin])
        default:
            return nil
        }
    }
}

// MARK: - Links to the To Watch sources

extension MoviesToWatchViewController {
    private func link(forSource source: String?) -> ToWatchLink? {
        switch source {
        case "pinned":
            return .pinnedMovies
        case "watchlist":
            return .watchlist(.movies)
        case "favorites":
            return .favorites(.movies)
        case "collection":
            return .library(.movies)
        case nil:
            return nil
        default:
            guard let otherList = MovieToWatchSettings.shared.otherLists.first(where: { $0.id == source }) else { return nil }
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
        let settings = MovieToWatchSettings.shared
        var links = [ToWatchLink.pinnedMovies]
        if settings.watchlist {
            links.append(.watchlist(.movies))
        }
        if settings.recommended {
            links.append(.favorites(.movies))
        }
        if settings.collected {
            links.append(.library(.movies))
        }
        links += settings.otherLists.sorted { $0.rank < $1.rank }
            .filter { $0.enabled }
            .compactMap { ToWatchLink(list: $0.list, smartSearch: $0.smartSearch) }
        let configuration = UIAction(title: String(localized: "Configuration"), image: UIImage(systemName: "slider.horizontal.3")) { [weak self] _ in
            guard let self = self else { return }
            self.performSegue(withIdentifier: ViewControllerSegue.settings.rawValue, sender: nil)
        }
        return [UIMenu(options: .displayInline, children: links.map { $0.action(from: self) }),
                UIMenu(options: .displayInline, children: [configuration])]
    }
}

extension MoviesToWatchViewController: MediaTableViewCellDelegate {
    func cell(_ cell: MediaTableViewCell, action: MediaTableViewCell.Action) {
        guard let index = tableView.indexPath(for: cell) else { return }
        guard let wrapper = dataSource.itemIdentifier(for: index) else { return }

        switch wrapper {
        case .content(let media, _):
            if action == .details {
                performSegue(withIdentifier: ViewControllerSegue.details.rawValue, sender: MediaModel.movie(media.movie!))
            }
        default:
            break
        }
    }
}

extension MoviesToWatchViewController: ActivityHeaderTableViewCellDelegate {
    func action(for cell: ActivityHeaderTableViewCell) {
        performSegue(withIdentifier: "calendar", sender: nil)
    }
}

extension MoviesToWatchViewController: ToWatchSearchable {
    func updateSearchQuery(_ query: String) {
        guard query != searchQuery else { return }
        searchQuery = query
        beginSearch(for: query, animatingDifferences: true)
    }
}

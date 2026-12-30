//
//  PeoplesTableViewController.swift
//  Rippple
//
//  Created by Kevin Cador on 25/09/2019.
//  Copyright © Trakt. All rights reserved.
//

import Moya
import NVActivityIndicatorView
import Receiver
import UIKit

final class PeoplesTableViewController: UITableViewController {
    private let disposeBag = DisposeBag()

    var media: MediaModel!

    private let searchController = UISearchController(searchResultsController: nil)
    private var searchQuery = ""

    private var people: People? {
        didSet {
            updateDatasource()
        }
    }

    private var featuredPeople: [Person]? {
        didSet {
            updateDatasource()
        }
    }

    private var featuredPeopleTask: _Concurrency.Task<Void, Never>?

    /// A list shows its featured people instead of a title's cast and crew.
    private var showsFeaturedPeople: Bool {
        if case .list = media! { return true }
        return false
    }

    private var filteredFeaturedPeople: [Person] {
        return (featuredPeople ?? []).filter { searchQuery.isEmpty || $0.name.localizedCaseInsensitiveContains(searchQuery) }
    }

    private var filteredCast: [Cast] {
        return filterCast(people?.cast ?? [])
    }

    private var filteredGuestStars: [Cast] {
        return filterCast(people?.guestStars ?? [])
    }

    private func filterCast(_ cast: [Cast]) -> [Cast] {
        return cast.filter { cast in
            if searchQuery.isEmpty { return true }
            if let person = cast.person, person.name.localizedCaseInsensitiveContains(searchQuery) { return true }
            return cast.characters.contains { $0.localizedCaseInsensitiveContains(searchQuery) }
        }
    }

    private var filteredCrew: [Job] {
        return allCrew.filter { crew in
            if searchQuery.isEmpty { return true }
            if searchQuery == "" { return true }
            if let person = crew.person, person.name.localizedCaseInsensitiveContains(searchQuery) { return true }
            for job in crew.jobs where job.localizedCaseInsensitiveContains(searchQuery) {
                return true
            }
            return false
        }
    }

    private func updateDatasource() {
        var snapshot = NSDiffableDataSourceSnapshot<Section, Wrapper>()
        snapshot.appendSections([.content])

        func appendCast() {
            guard !filteredCast.isEmpty else { return }
            let title = people?.guestStars?.isEmpty == false ? String(localized: "Main Cast") : String(localized: "Cast")
            snapshot.appendItems([.header(title, String(format: NSLocalizedString("%@ member%@", comment: ""), "\(filteredCast.count)", "\(filteredCast.count > 1 ? "s" : "")"))])
            for cast in filteredCast {
                snapshot.appendItems([.cast(cast)])
            }
        }

        func appendGuestStars() {
            guard !filteredGuestStars.isEmpty else { return }
            snapshot.appendItems([.header(String(localized: "Supporting Cast"), String(format: NSLocalizedString("%@ member%@", comment: ""), "\(filteredGuestStars.count)", "\(filteredGuestStars.count > 1 ? "s" : "")"))])
            for guest in filteredGuestStars {
                snapshot.appendItems([.guest(guest)])
            }
        }

        func appendCrew() {
            guard !filteredCrew.isEmpty else { return }
            snapshot.appendItems([.header(String(localized: "Crew"), String(format: NSLocalizedString("%@ member%@", comment: ""), "\(filteredCrew.count)", "\(filteredCrew.count > 1 ? "s" : "")"))])
            for crew in filteredCrew {
                snapshot.appendItems([.crew(crew)])
            }
        }

        func appendFeaturedPeople() {
            let people = filteredFeaturedPeople
            guard !people.isEmpty else { return }
            snapshot.appendItems([.header(String(localized: "Featured People"), "\(people.count) \(people.count > 1 ? "people" : "person")")])
            snapshot.appendItems(people.map { .person($0) })
        }

        appendFeaturedPeople()
        appendCast()
        appendGuestStars()
        appendCrew()

        DispatchQueue.main.async {
            self.dataSource.apply(snapshot, animatingDifferences: false)
        }
    }

    private var allCrew: [Job] {
        guard let people = people, let crew = people.crew else { return [Job]() }
        var jobs = [Job]()
        jobs += crew.createdBy ?? [Job]()
        jobs += crew.directing ?? [Job]()
        jobs += crew.writing ?? [Job]()
        jobs += crew.production ?? [Job]()
        jobs += crew.art ?? [Job]()
        jobs += crew.camera ?? [Job]()
        jobs += crew.visualEffects ?? [Job]()
        jobs += crew.sound ?? [Job]()
        jobs += crew.lighting ?? [Job]()
        jobs += crew.editing ?? [Job]()
        jobs += crew.crew ?? [Job]()
        return jobs
    }

    @IBOutlet var emptyView: UIView!

    @IBOutlet var errorView: UIView!

    private var cancellable: Cancellable?

    deinit {
        if let cancellable = cancellable {
            cancellable.cancel()
        }
        featuredPeopleTask?.cancel()
    }

    /// Empty
    private var showEmpty: Bool {
        return error != nil
    }

    /// Paging Management
    private var showLoading = true {
        didSet {
            updateTitle()
        }
    }

    /// Error Management
    private var error: Error?

    private enum Section: Int {
        case content
    }

    private enum Wrapper: Hashable {
        case cast(Cast)
        case guest(Cast)
        case crew(Job)
        case person(Person)
        case header(String, String)
    }

    private lazy var dataSource = UITableViewDiffableDataSource<Section, Wrapper>(tableView: tableView) { [weak self] tableView, _, item in
        guard let self = self else { return nil }

        switch item {
        case .cast(let cast), .guest(let cast):
            let cell = tableView.dequeueReusableCell(withIdentifier: "people") as! PeopleTableViewCell
            cell.showsEpisodeCount = self.media.episode == nil
            cell.cast = cast
            return cell
        case .crew(let crew):
            let cell = tableView.dequeueReusableCell(withIdentifier: "people") as! PeopleTableViewCell
            cell.crew = crew
            return cell
        case .person(let person):
            let cell = tableView.dequeueReusableCell(withIdentifier: "people") as! PeopleTableViewCell
            cell.person = person
            return cell
        case .header(let title, let subtitle):
            let cell = tableView.dequeueReusableCell(withIdentifier: "header") as! ActivityHeaderTableViewCell
            cell.title.text = title
            cell.subtitle?.text = subtitle
            return cell
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        navigationItem.style = .browser
        navigationItem.title = media.mediaTitle
        navigationItem.subtitle = String(localized: "Loading...")
        let down = UIBarButtonItem(image: UIImage(systemName: "chevron.down"),
                                   primaryAction: UIAction { [weak self] _ in
                                       self?.scrollToNextSectionHeader()
                                   })
        let up = UIBarButtonItem(image: UIImage(systemName: "chevron.up"),
                                 primaryAction: UIAction { [weak self] _ in
                                     self?.scrollToPreviousSectionHeader()
                                 })
        if showsFeaturedPeople == false {
            navigationItem.rightBarButtonItems = [down, up]
        }

        tableView.allowsFocus = false
        tableView.register(UINib(nibName: "PeopleTableViewCell", bundle: nil), forCellReuseIdentifier: "people")
        tableView.register(UINib(nibName: "ActivityHeaderTableViewCell", bundle: nil), forCellReuseIdentifier: "header")
        tableView.separatorStyle = .none

        searchController.searchResultsUpdater = self
        searchController.obscuresBackgroundDuringPresentation = false
        searchController.hidesNavigationBarDuringPresentation = false

        searchController.searchBar.placeholder = showsFeaturedPeople ? String(localized: "Search name") : String(localized: "Search name, character, or job")
        searchController.searchBar.tintColor = UIColor(asset: .globalTint)
        searchController.searchBar.delegate = self
        searchController.searchBar.barTintColor = nil
        searchController.searchBar.barStyle = .default
        searchController.searchBar.isTranslucent = true

        navigationItem.hidesSearchBarWhenScrolling = true
        navigationItem.searchController = searchController

        fetchPeople()

        #if !targetEnvironment(macCatalyst)
        refreshControl = UIRefreshControl()
        #endif
        refreshControl?.addTarget(self, action: #selector(refresh(_:)), for: .valueChanged)

        commandReceiver.listen { [weak self] keyCommand in
            guard let self = self else { return }
            if keyCommand.input == "R", keyCommand.modifierFlags == .command {
                self.refresh(self.refreshControl as Any)
            }
        }.disposed(by: disposeBag)
    }

    @objc func refresh(_ sender: Any) {
        fetchPeople()
    }

    @IBAction func retry(_ sender: Any) {
        showLoading = true
        error = nil
        tableView.reloadData()
        fetchPeople()
    }

    private func reset() {
        if let cancellable = cancellable {
            cancellable.cancel()
        }
        retry(self)
    }

    func fetchPeople() {
        switch media! {
        case .movie(let movie):
            cancellable = TraktAPIProvider.provider.request(TraktAPIService.peopleMovie(id: movie.identifiers.trakt!),
                                                            callbackQueue: DispatchQueue.global(qos: .userInitiated)) { [weak self] result in
                guard let self = self else { return }

                defer {
                    DispatchQueue.main.async {
                        self.refreshControl?.isEnabled = true
                        self.refreshControl?.endRefreshing()
                    }
                }

                switch result {
                case .success(let moyaResponse):
                    do {
                        let response = try moyaResponse.filterSuccessfulStatusCodes()

                        let people = try response.map(People.self, using: TraktAPIProvider.decoder)

                        DispatchQueue.main.async {
                            self.showLoading = false
                            self.error = nil
                            self.people = people
                        }
                    } catch {
                        DispatchQueue.main.async {
                            print("Failed fetching people \(error)")
                            self.error = error
                            self.showLoading = false
                            self.tableView.reloadData()
                        }
                    }
                case .failure(let error):
                    DispatchQueue.main.async {
                        print("Failed fetching people \(error)")
                        self.error = error
                        self.showLoading = false
                        self.tableView.reloadData()
                    }
                }
            }
        case .show(let show):
            cancellable = TraktAPIProvider.provider.request(TraktAPIService.peopleShow(id: show.identifiers.trakt!, extended: .guestStars),
                                                            callbackQueue: DispatchQueue.global(qos: .userInitiated)) { [weak self] result in
                guard let self = self else { return }

                defer {
                    DispatchQueue.main.async {
                        self.refreshControl?.isEnabled = true
                        self.refreshControl?.endRefreshing()
                    }
                }

                switch result {
                case .success(let moyaResponse):
                    do {
                        let response = try moyaResponse.filterSuccessfulStatusCodes()

                        let people = try response.map(People.self, using: TraktAPIProvider.decoder)

                        DispatchQueue.main.async {
                            self.showLoading = false
                            self.error = nil
                            self.people = people
                        }
                    } catch {
                        DispatchQueue.main.async {
                            print("Error fetching people \(error)")
                            self.error = error
                            self.showLoading = false
                            self.tableView.reloadData()
                        }
                    }
                case .failure(let error):
                    DispatchQueue.main.async {
                        print("Failed fetching people \(error)")
                        self.error = error
                        self.showLoading = false
                        self.tableView.reloadData()
                    }
                }
            }
        case .episode(let episode, let show):
            cancellable = TraktAPIProvider.provider.request(TraktAPIService.peopleEpisode(id: show.identifiers.trakt!, season: episode.season, episode: episode.number, extended: .guestStars),
                                                            callbackQueue: DispatchQueue.global(qos: .userInitiated)) { [weak self] result in
                guard let self = self else { return }

                defer {
                    DispatchQueue.main.async {
                        self.refreshControl?.isEnabled = true
                        self.refreshControl?.endRefreshing()
                    }
                }

                switch result {
                case .success(let moyaResponse):
                    do {
                        let response = try moyaResponse.filterSuccessfulStatusCodes()

                        let people = try response.map(People.self, using: TraktAPIProvider.decoder)

                        DispatchQueue.main.async {
                            self.showLoading = false
                            self.error = nil
                            self.people = people
                        }
                    } catch {
                        DispatchQueue.main.async {
                            print("Error fetching people \(error)")
                            self.error = error
                            self.showLoading = false
                            self.tableView.reloadData()
                        }
                    }
                case .failure(let error):
                    DispatchQueue.main.async {
                        print("Failed fetching people \(error)")
                        self.error = error
                        self.showLoading = false
                        self.tableView.reloadData()
                    }
                }
            }
        case .season(let season, let show):
            cancellable = TraktAPIProvider.provider.request(TraktAPIService.peopleSeason(id: show.identifiers.trakt!, season: season.number, extended: .guestStars),
                                                            callbackQueue: DispatchQueue.global(qos: .userInitiated)) { [weak self] result in
                guard let self = self else { return }

                defer {
                    DispatchQueue.main.async {
                        self.refreshControl?.isEnabled = true
                        self.refreshControl?.endRefreshing()
                    }
                }

                switch result {
                case .success(let moyaResponse):
                    do {
                        let response = try moyaResponse.filterSuccessfulStatusCodes()

                        let people = try response.map(People.self, using: TraktAPIProvider.decoder)

                        DispatchQueue.main.async {
                            self.showLoading = false
                            self.error = nil
                            self.people = people
                        }
                    } catch {
                        DispatchQueue.main.async {
                            print("Error fetching people \(error)")
                            self.error = error
                            self.showLoading = false
                            self.tableView.reloadData()
                        }
                    }
                case .failure(let error):
                    DispatchQueue.main.async {
                        print("Failed fetching people \(error)")
                        self.error = error
                        self.showLoading = false
                        self.tableView.reloadData()
                    }
                }
            }
        case .list(let list):
            fetchFeaturedPeople(of: list)
        case .showProgress:
            fatalError()
        }
    }

    private func fetchFeaturedPeople(of list: List) {
        featuredPeopleTask?.cancel()
        featuredPeopleTask = _Concurrency.Task { [weak self] in
            let result: Result<[Person], Error>
            do {
                result = try .success(await TraktAPIProvider.fetchFeaturedPeople(list: list))
            } catch {
                result = .failure(error)
            }

            await MainActor.run { [weak self] in
                guard let self = self, _Concurrency.Task.isCancelled == false else { return }
                self.refreshControl?.isEnabled = true
                self.refreshControl?.endRefreshing()
                self.showLoading = false

                switch result {
                case .success(let people):
                    self.error = nil
                    self.featuredPeople = people
                case .failure(let error):
                    print("Failed fetching featured people \(error)")
                    self.error = error
                    self.tableView.reloadData()
                }
            }
        }
    }

    @IBSegueAction
    func makePeopleViewController(coder: NSCoder, sender: Any?) -> PeopleViewController? {
        PeopleViewController(coder: coder,
                             cast: sender as? Cast ?? nil,
                             job: sender as? Job ?? nil,
                             person: sender as? Person ?? nil)
    }
}

extension PeoplesTableViewController {
    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        guard let item = dataSource.itemIdentifier(for: indexPath) else { return }
        switch item {
        case .cast(let cast), .guest(let cast):
            performSegue(withIdentifier: "people", sender: cast)
        case .crew(let crew):
            performSegue(withIdentifier: "people", sender: crew)
        case .person(let person):
            performSegue(withIdentifier: "people", sender: person)
        case .header:
            return
        }
    }

    override func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath, point: CGPoint) -> UIContextMenuConfiguration? {
        guard let item = dataSource.itemIdentifier(for: indexPath) else { return nil }

        if let cell = tableView.cellForRow(at: indexPath) as? PeopleTableViewCell {
            if cell.avatarImageView.image == nil { return nil }

            return UIContextMenuConfiguration(identifier: indexPath as NSCopying,
                                              previewProvider: {
                                                  let mediaPreviewViewController = UIStoryboard(name: "PersonPreview",
                                                                                                bundle: nil).instantiateInitialViewController() as! PeoplePreviewViewController

                                                  switch item {
                                                  case .cast(let cast), .guest(let cast):
                                                      mediaPreviewViewController.person = cast.person
                                                  case .crew(let crew):
                                                      mediaPreviewViewController.person = crew.person
                                                  case .person(let person):
                                                      mediaPreviewViewController.person = person
                                                  case .header:
                                                      fatalError()
                                                  }

                                                  mediaPreviewViewController.preferredContentSize = CGSize(width: 500,
                                                                                                           height: 500 * 1.5)
                                                  return mediaPreviewViewController
                                              }, actionProvider: { _ -> UIMenu? in
                                                  UIMenu(children: [])
                                              })
        }

        return nil
    }

    override func tableView(_ tableView: UITableView, previewForHighlightingContextMenuWithConfiguration configuration: UIContextMenuConfiguration) -> UITargetedPreview? {
        guard let indexPath = configuration.identifier as? IndexPath else { return nil }
        if let cell = tableView.cellForRow(at: indexPath) as? PeopleTableViewCell {
            return UITargetedPreview(view: cell.avatarContainer, parameters: UIPreviewParameters())
        }
        return nil
    }

    override func tableView(_ tableView: UITableView, previewForDismissingContextMenuWithConfiguration configuration: UIContextMenuConfiguration) -> UITargetedPreview? {
        guard let indexPath = configuration.identifier as? IndexPath else { return nil }
        if let cell = tableView.cellForRow(at: indexPath) as? PeopleTableViewCell {
            return UITargetedPreview(view: cell.avatarContainer, parameters: UIPreviewParameters())
        }
        return nil
    }

    override func tableView(_ tableView: UITableView, willPerformPreviewActionForMenuWith configuration: UIContextMenuConfiguration, animator: UIContextMenuInteractionCommitAnimating) {
        guard let indexPath = configuration.identifier as? IndexPath else { return }

        guard let item = dataSource.itemIdentifier(for: indexPath) else { return }
        switch item {
        case .cast(let cast), .guest(let cast):
            performSegue(withIdentifier: "people", sender: cast)
        case .crew(let crew):
            performSegue(withIdentifier: "people", sender: crew)
        case .person(let person):
            performSegue(withIdentifier: "people", sender: person)
        case .header:
            return
        }
    }
}

extension PeoplesTableViewController: UISearchResultsUpdating {
    func updateSearchResults(for searchController: UISearchController) {
        searchQuery = searchController.searchBar.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        updateDatasource()
    }
}

extension PeoplesTableViewController: UISearchBarDelegate {}

private extension PeoplesTableViewController {
    func updateTitle() {
        if showLoading {
            navigationItem.subtitle = String(localized: "Loading...")
        } else {
            navigationItem.subtitle = showsFeaturedPeople ? String(localized: "Featured People") : String(localized: "Cast & Crew")
        }
    }

    func scrollToNextSectionHeader() {
        guard let currentIndexPath = topVisibleIndexPath() else { return }
        guard let targetIndexPath = sectionHeaderIndexPaths.first(where: { indexPath in
            indexPath.section > currentIndexPath.section || (indexPath.section == currentIndexPath.section && indexPath.row > currentIndexPath.row)
        }) else { return }

        tableView.scrollToRow(at: targetIndexPath,
                              at: .top,
                              animated: true)
    }

    func scrollToPreviousSectionHeader() {
        guard let currentIndexPath = topVisibleIndexPath() else { return }
        guard let targetIndexPath = sectionHeaderIndexPaths.last(where: { indexPath in
            indexPath.section < currentIndexPath.section || (indexPath.section == currentIndexPath.section && indexPath.row < currentIndexPath.row)
        }) else { return }

        tableView.scrollToRow(at: targetIndexPath,
                              at: .top,
                              animated: true)
    }

    var sectionHeaderIndexPaths: [IndexPath] {
        return dataSource.snapshot().itemIdentifiers.compactMap { item -> IndexPath? in
            guard case .header = item else { return nil }
            return dataSource.indexPath(for: item)
        }.sorted { lhs, rhs in
            if lhs.section == rhs.section {
                return lhs.row < rhs.row
            }
            return lhs.section < rhs.section
        }
    }

    func topVisibleIndexPath() -> IndexPath? {
        let topPoint = CGPoint(x: 0.0,
                               y: tableView.adjustedContentInset.top + tableView.contentOffset.y + 1.0)
        if let indexPath = tableView.indexPathForRow(at: topPoint) {
            return indexPath
        }

        return tableView.indexPathsForVisibleRows?.sorted { lhs, rhs in
            if lhs.section == rhs.section {
                return lhs.row < rhs.row
            }
            return lhs.section < rhs.section
        }.first
    }
}

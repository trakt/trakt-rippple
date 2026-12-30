//
//  ShelfManager.swift
//  Rippple
//
//  Created by Kevin Cador on 24/07/2024.
//  Copyright © Trakt. All rights reserved.
//

import Foundation
import Receiver
import UIKit

let (onShelfChangedTransmitter, onShelfChangedReceiver) = Receiver<String>.make(with: .warm(upTo: 1))

struct ShelfSortConfiguration: Equatable {
    let by: String
    let how: String
}

struct ShelfModuleEditConfiguration {
    let name: String
    let module: String
    let ignoresWatched: Bool
    let sort: ShelfSortConfiguration
    let buttonStyle: ShelfBrowseActionButtonStyle
    let showsTitle: Bool
}

enum ShelfBrowseActionButtonStyle: String, Codable, CaseIterable, Equatable, Hashable {
    case none
    case ellipsis
    case checkmark
    case play
    case plus

    var label: String {
        switch self {
        case .none:
            return String(localized: "Default")
        case .ellipsis:
            return String(localized: "Track Menu")
        case .checkmark:
            return String(localized: "Mark Watched")
        case .play:
            return String(localized: "Check In")
        case .plus:
            return String(localized: "Mark Watched On...")
        }
    }

    var systemImageName: String? {
        switch self {
        case .none:
            return nil
        case .ellipsis:
            return "ellipsis"
        case .checkmark:
            return "checkmark"
        case .play:
            return "play"
        case .plus:
            return "plus"
        }
    }
}

private extension StringProtocol {
    var lines: [SubSequence] {
        split(whereSeparator: \.isNewline)
    }

    var removingAllExtraNewLines: String {
        lines.joined(separator: "\n")
    }
}

final class ShelfManager {
    static let shared = ShelfManager()

    private let disposeBag = DisposeBag()

    private init() {
        // NSUbiquitousKeyValueStore.default.removeObject(forKey: "ShelfManager.shelf")
        if let shelf = NSUbiquitousKeyValueStore.default.string(forKey: "ShelfManager.shelf") {
            var sanitizedShelf = ""
            for line in shelf.removingAllExtraNewLines.components(separatedBy: .newlines) {
                let jsonData = line.data(using: .utf8)!
                do {
                    _ = try JSONDecoder().decode(BrowseViewController.ModuleType.self, from: jsonData)
                    sanitizedShelf += "\(line)\n"
                } catch {
                    print("Couldn't parse JSON line! \(error)")
                }
            }
            self.shelf = sanitizedShelf.removingAllExtraNewLines
        } else {
            shelf = ""
        }
        broadcastShelf()
    }

    private func broadcastShelf() {
        let shelf = self.shelf.removingAllExtraNewLines
        onShelfChangedTransmitter.broadcast(shelf)
        print("Shelf Transmited:\n\(shelf)")
    }

    var shelf: String = "default" {
        didSet {
            if shelf != oldValue {
                broadcastShelf()
                NSUbiquitousKeyValueStore.default.set(shelf.trimmingCharacters(in: .newlines), forKey: "ShelfManager.shelf")
            }
        }
    }

    func move(from source: IndexSet, to destination: Int) {
        guard canRewriteShelf() else { return }
        var modules = shelfModules
        modules.move(fromOffsets: source, toOffset: destination)
        shelf = modules.map { $0.shelfLine }.joined(separator: "\n")
    }

    func delete(at indexSet: IndexSet) {
        guard canRewriteShelf() else { return }
        var modules = shelfModules
        modules.remove(atOffsets: indexSet)
        shelf = modules.map { $0.shelfLine }.joined(separator: "\n")
    }

    /// Returns false when nothing was saved, so an editor keeps the row the Shelf still holds.
    func edit(module: BrowseViewController.ModuleType,
              with configuration: ShelfModuleEditConfiguration) -> Bool {
        let modules = shelfModules
        guard modules.contains(module), canRewriteShelf() else { return false }
        shelf = modules.map {
            if $0 == module {
                let filter = $0.filter.updating(name: configuration.name,
                                                ignoreWatched: configuration.ignoresWatched,
                                                sort: configuration.sort)
                return BrowseViewController.ModuleType(module: configuration.module,
                                                       filter: filter,
                                                       buttonStyle: configuration.buttonStyle == .none ? nil : configuration.buttonStyle,
                                                       showsTitle: configuration.showsTitle ? nil : false).shelfLine
            } else {
                return $0.shelfLine
            }
        }.joined(separator: "\n")
        return true
    }

    var shelfModules: [BrowseViewController.ModuleType] {
        do {
            let jsonString = "[\(shelf.removingAllExtraNewLines.components(separatedBy: .newlines).joined(separator: ","))]"
            let jsonData = jsonString.data(using: .utf8)!
            return try JSONDecoder().decode([BrowseViewController.ModuleType].self, from: jsonData)
        } catch {
            print("Couldn't set shelf modules! \(error)")
            return [BrowseViewController.ModuleType]()
        }
    }

    /// Saving re-writes every row as this version understands it, which would lose what a newer Rippple added.
    var hasRowsFromNewerVersion: Bool {
        shelf.removingAllExtraNewLines.components(separatedBy: .newlines).contains { line in
            guard let data = line.data(using: .utf8),
                  let row = try? JSONDecoder().decode(ShelfRowRequirements.self, from: data) else {
                return false
            }
            let knowsStyle = row.buttonStyle.map { ShelfBrowseActionButtonStyle(rawValue: $0) != nil } ?? true
            return !BrowseViewController.ModuleType.knownModules.contains(row.module) || !knowsStyle
        }
    }

    /// An editor opened before iCloud brought rows from a newer Rippple must not save over them.
    private func canRewriteShelf() -> Bool {
        guard hasRowsFromNewerVersion else { return true }
        DispatchQueue.main.async {
            SwiftMessages.show(message: String(localized: "Update Rippple to edit this Shelf"))
        }
        return false
    }

    func setup() {
        NotificationCenter.default.addObserver(self,
                                               selector: #selector(ubiquitousKeyValueStoreDidChange(_:)),
                                               name: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
                                               object: NSUbiquitousKeyValueStore.default)

        if NSUbiquitousKeyValueStore.default.synchronize() == false {
            print("Couldn't synchronize the iCloud key-value store.")
            assertionFailure("This app was not built with the proper entitlement requests.")
        }
    }

    @objc func ubiquitousKeyValueStoreDidChange(_ notification: NSNotification) {
        // iCloud posts this on a background queue, and Shelf listeners update UIKit, such as the Mac toolbar menu.
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.ubiquitousKeyValueStoreDidChange(notification)
            }
            return
        }
        if let keys = notification.userInfo?[NSUbiquitousKeyValueStoreChangedKeysKey] as? [String] {
            for key in keys where key == "ShelfManager.shelf" {
                if let shelf = NSUbiquitousKeyValueStore.default.string(forKey: "ShelfManager.shelf") {
                    var sanitizedShelf = ""
                    for line in shelf.removingAllExtraNewLines.components(separatedBy: .newlines) {
                        let jsonData = line.data(using: .utf8)!
                        do {
                            _ = try JSONDecoder().decode(BrowseViewController.ModuleType.self, from: jsonData)
                            sanitizedShelf += "\(line)\n"
                        } catch {
                            print("Couldn't parse JSON line! \(error)")
                        }
                    }
                    self.shelf = sanitizedShelf.removingAllExtraNewLines
                    return
                }
            }
        }
    }
}

private struct ShelfRowRequirements: Decodable {
    let module: String
    let buttonStyle: String?
}

private extension BrowseViewController.ModuleType {
    var shelfLine: String {
        let encoder = JSONEncoder()
        guard let data = try? encoder.encode(self),
              let string = String(data: data, encoding: .utf8) else {
            return "{ \"module\": \"\(module)\", \(filter.filterString) }"
        }
        return string
    }
}

extension SavedFilter {
    public func shelf(onTop: Bool, module: String? = "L1") {
        if !PurchaseManager.shared.purchased {
            UIApplication.shared.switchToPurchase(for: .shelf)
            return
        }

        if onTop {
            ShelfManager.shared.shelf = """
            { "module": "\(module ?? "L1")", \(filterString) }\n
            """ + ShelfManager.shared.shelf
        } else {
            ShelfManager.shared.shelf += """
            \n{ "module": "\(module ?? "L1")", \(filterString) }
            """
        }
    }

    public func unshelf() {
        let lines = ShelfManager.shared.shelf.components(separatedBy: "\n")
        var newShelf = ""
        for line in lines where !matchesShelf(line: line) {
            newShelf += "\(line)\n"
        }
        ShelfManager.shared.shelf = newShelf.trimmingCharacters(in: .newlines)
    }

    fileprivate var filterString: String {
        return """
        "filter": { "section": "\(section)", "name": "\(name.replacingOccurrences(of: "\"", with: "\\\""))", "path": "\(path)", "query": "\(query)" }
        """
    }

    fileprivate func filterString(with name: String, ignoreWatched: Bool, sort: ShelfSortConfiguration) -> String {
        return updating(name: name, ignoreWatched: ignoreWatched, sort: sort).filterString
    }

    fileprivate func updating(name: String, ignoreWatched: Bool, sort: ShelfSortConfiguration) -> SavedFilter {
        var parts = query.split(separator: "&").map(String.init).filter {
            let part = $0.lowercased()
            return !part.hasPrefix("ignore_watched=") && !part.hasPrefix("sort_by=") && !part.hasPrefix("sort_how=")
        }
        if ignoreWatched {
            parts.append("ignore_watched=true")
        }
        if !sort.by.isEmpty && !sort.how.isEmpty {
            parts.append("sort_by=\(sort.by)")
            parts.append("sort_how=\(sort.how)")
        }
        let updatedQuery = parts.joined(separator: "&")
        return SavedFilter(section: section,
                           name: name,
                           path: path,
                           query: updatedQuery,
                           limit: limit)
    }

    var isShelved: Bool {
        return ShelfManager.shared.shelf
            .components(separatedBy: "\n")
            .contains { matchesShelf(line: $0) }
    }

    private var shelfPaths: [String] {
        if path == "/media/trending" {
            return ["/media/trending", "/all/trending"]
        }
        if path == "/all/trending" {
            return ["/all/trending", "/media/trending"]
        }
        return [path]
    }

    /// Rows edited on the Shelf are re-encoded as compact JSON, so lines are decoded rather than matched as text.
    private func matchesShelf(line: String) -> Bool {
        guard let data = line.data(using: .utf8),
              let module = try? JSONDecoder().decode(BrowseViewController.ModuleType.self, from: data) else {
            return false
        }
        return module.filter.section == section && shelfPaths.contains(module.filter.path) &&
            StreamingServicesManager.normalizedQuery(module.filter.query) == StreamingServicesManager.normalizedQuery(query)
    }
}

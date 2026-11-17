//
//  AppIntentsTests.swift
//  AppIntentsTests
//
//  Created by Kevin Cador on 13/11/2026.
//  Copyright © Trakt. All rights reserved.
//

import AppIntentsTesting
import UniformTypeIdentifiers
import XCTest

/// Runs Rippple's intents and entity queries the way Siri, Shortcuts and Spotlight do: out of process, by name.
/// Needs a network connection. The Spotlight test also needs a signed-in account with a watchlist or To Watch items.
final class AppIntentsTests: XCTestCase {
    private let app = XCUIApplication()
    private var definitions: IntentDefinitions!

    private var mediaEntity: AppEntityDefinition {
        definitions.entities["MediaEntity"]
    }

    override func setUp() async throws {
        continueAfterFailure = false
        await MainActor.run {
            app.launchArguments += ["-AppleLocale", "en_US", "-AppleLanguages", "(en)"]
            app.launch()
        }
        definitions = IntentDefinitions(bundleIdentifier: "tv.trakt.rippple")
    }

    func testMediaSearchReturnsTitledMoviesAndShows() async throws {
        let results = try await mediaEntity.entities(matching: "Inception")
        XCTAssertFalse(results.isEmpty)

        for result in results {
            let title: String = try result.title
            XCTAssertFalse(title.isEmpty)
            let type: AnyAppEnum = try result.type
            XCTAssertTrue(["movie", "show"].contains(type.rawValue), "Unexpected media type \(type.rawValue)")
        }

        let titles: [String] = try results.map { try $0.title }
        XCTAssertTrue(titles.contains("Inception"))
    }

    func testSuggestedMediaAreTitled() async throws {
        let results = try await mediaEntity.suggestedEntities()
        XCTAssertFalse(results.isEmpty)

        for result in results {
            let title: String = try result.title
            XCTAssertFalse(title.isEmpty)
        }
    }

    func testMovieExportsAsTitleAndYear() async throws {
        let results = try await mediaEntity.entities(matching: "Inception")
        let movie = try XCTUnwrap(results.first { (try? $0.title as String) == "Inception" })

        let file = try await movie.exported(as: .plainText)
        XCTAssertEqual(String(decoding: file.data, as: UTF8.self), "Inception (2010)")
    }

    func testSpotlightOnlyHoldsMoviesAndShows() async throws {
        let results = try await mediaEntity.spotlightQuery()
        try XCTSkipIf(results.isEmpty, "Nothing indexed: sign in to an account with a watchlist or To Watch items.")

        for result in results {
            let type: AnyAppEnum = try result.type
            XCTAssertTrue(["movie", "show"].contains(type.rawValue), "Unexpected media type \(type.rawValue)")
        }
    }

    func testSpotlightFindsIndexedMediaByTitle() async throws {
        let indexed = try await mediaEntity.spotlightQuery()
        try XCTSkipIf(indexed.isEmpty, "Nothing indexed: sign in to an account with a watchlist or To Watch items.")
        let media = indexed[0]
        let title: String = try media.title

        let results = try await mediaEntity.spotlightQuery(title)
        XCTAssertTrue(results.contains { $0.identifier == media.identifier }, "\(title) not found by its title")
    }
}

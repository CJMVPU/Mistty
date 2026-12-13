//
//  MisttyTitleUITests.swift
//  MisttyUITests
//
//  Created by luca on 13.10.2025.
//

import XCTest

final class MisttyTitleUITests: MisttyCustomConfigCase {
    override func setUp() async throws {
        try await super.setUp()
        try updateConfig(#"title = "MisttyUITestsLaunchTests""#)
    }

    @MainActor
    func testTitle() throws {
        let app = try misttyApplication()
        app.launch()

        XCTAssertEqual(app.windows.firstMatch.title, "MisttyUITestsLaunchTests", "Oops, `title=` doesn't work!")
    }
}

import XCTest
import Foundation
@testable import storescreens_cli

final class LaurelsCommandTests: XCTestCase {
    func testBundledPackContainsEveryRuntimeResource() throws {
        let directory = try LaurelsCommand.resourceDirectory()
        for name in ["build.py", "example.yml", "laurel.svg", "laurel-slender.svg", "laurel-wreath.svg",
                     "laurel-sprig.svg", "laurels.css", "laurels.js", "template.html"] {
            XCTAssertTrue(FileManager.default.fileExists(atPath: directory.appendingPathComponent(name).path), name)
        }
    }

    func testTemplateAndLayoutOptionsCannotBeMixed() throws {
        XCTAssertNoThrow(try LaurelsCommand.parse(["--print-template"]))
        XCTAssertThrowsError(try LaurelsCommand.parse(["--print-template", "layout.yml"]))
        XCTAssertThrowsError(try LaurelsCommand.parse(["layout.yml"]))
        XCTAssertThrowsError(try LaurelsCommand.parse(["--output", "out"]))
    }

    func testLayoutPathsWithSpacesArePreserved() throws {
        let command = try LaurelsCommand.parse(["marketing copy/laurels.yml", "--output", "generated artwork", "--size", "2064x2752", "--render"])
        XCTAssertEqual(command.config, "marketing copy/laurels.yml")
        XCTAssertEqual(command.output, "generated artwork")
        XCTAssertEqual(command.size, "2064x2752")
        XCTAssertTrue(command.render)
    }

    func testMissingKoubouHasActionableInstructions() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        XCTAssertThrowsError(try LaurelsCommand.pythonForKoubou(path: directory.path)) { error in
            XCTAssertTrue(String(describing: error).contains("brew install bitomule/tap/koubou"))
        }
    }

    func testUsesKoubouPrivatePythonInsteadOfUnrelatedPythonOnPath() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let python = directory.appendingPathComponent("python3.12")
        let kou = directory.appendingPathComponent("kou")
        try "#!/bin/sh\nexit 0\n".write(to: python, atomically: true, encoding: .utf8)
        try "#!\(python.path)\n".write(to: kou, atomically: true, encoding: .utf8)
        for file in [python, kou] {
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        }
        XCTAssertEqual(try LaurelsCommand.pythonForKoubou(path: directory.path), python.path)
    }
}

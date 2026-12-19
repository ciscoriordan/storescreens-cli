import XCTest
@testable import storescreens_cli

final class CaptureCommandTests: XCTestCase {
    func testCaptureFlagsSurviveTheSharedOrchestratorRewrite() throws {
        let command = try CaptureCommand.parse(["--locale", "el", "--appearance", "dark", "--only", "Home,Search", "--xcresult", "--no-parallel"])
        XCTAssertEqual(command.locale, ["el"])
        XCTAssertEqual(command.appearance, ["dark"])
        XCTAssertEqual(command.only, "Home,Search")
        XCTAssertTrue(command.xcresult)
        XCTAssertTrue(command.noParallel)
    }

    func testInvalidRetriesAreRejectedBeforeStartingXcode() {
        XCTAssertThrowsError(try CaptureCommand.parse(["--retries", "-1"]))
    }

    func testGeneratedHarnessSupportsFilesystemAndAttachmentCollection() throws {
        let source = try SetupCommand().generateTestFile(screenNames: ["Home", "Quoted \"screen\""])
        XCTAssertTrue(source.contains("screenshot.pngRepresentation.write"))
        XCTAssertTrue(source.contains("XCTAttachment(screenshot:"))
        XCTAssertTrue(source.contains("harness.json"))
        XCTAssertTrue(source.contains("takeScreenshot(named: \"Home\")"))
        XCTAssertFalse(source.contains("{{SCREENSHOT_CALLS}}"))
        XCTAssertTrue(source.contains("Quoted\\\"screen\\\""))
    }

    /// `setup` writes the same harness into iOS, watchOS and macOS UI-test
    /// targets; the iPhone Duo code must stay out of the other platforms'
    /// builds. Runs the repository's type-check script against each SDK the
    /// selected Xcode has.
    func testGeneratedHarnessTypeChecksForEveryPlatform() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [root.appendingPathComponent("scripts/typecheck-harness.sh").path]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, text)
    }
}

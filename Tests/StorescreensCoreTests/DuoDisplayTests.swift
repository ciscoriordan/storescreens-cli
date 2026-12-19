import XCTest
import Yams
@testable import StorescreensCore

/// The iPhone Duo's displays as its CoreSimulator device type lists them.
private let duoOuter = BuiltInDisplay(screenID: 1, width: 1398, height: 2034)
private let duoInner = BuiltInDisplay(screenID: 3, width: 2007, height: 2853)

private func duoDevice(display: DeviceDisplay?, name: String = "iPhone Duo") -> ResolvedDevice {
    ResolvedDevice(
        simulatorName: name, udid: "duo", deviceTypeIdentifier: "com.apple.CoreSimulator.SimDeviceType.iPhone-Duo",
        appStoreSize: AppStoreScreenSize(width: 1398, height: 2034, productFamily: 1),
        builtInDisplays: [duoOuter, duoInner], display: display
    )
}

/// Verifies how StoreScreens reads the iPhone Duo's two built-in displays
/// from its device type.
final class BuiltInDisplayParsingTests: XCTestCase {

    func testKeepsOnlyIntegratedDisplaysOuterFirst() {
        // Shape of the iPhone-Duo device type's capabilities.plist, with the
        // inner display listed before the outer one to check the ordering.
        let capabilities: [String: Any] = ["capabilities": ["displays": [
            ["screenID": 3, "width": 2007, "height": 2853, "displayType": "integrated", "nativeOrientation": 270, "deviceName": "primary-1"],
            ["screenID": 2, "width": 720, "height": 480, "displayType": "carplay"],
            ["screenID": 1, "width": 1398, "height": 2034, "displayType": "integrated", "nativeOrientation": 0, "deviceName": "primary"],
            ["screenID": 4, "width": 7680, "height": 4320, "displayType": "external"],
        ]]]
        XCTAssertEqual(DeviceMapping.builtInDisplays(in: capabilities), [duoOuter, duoInner])
    }

    func testOneDisplayDevicesAndOldLayoutsHaveNoSecondDisplay() {
        let single: [String: Any] = ["capabilities": ["displays": [
            ["screenID": 1, "width": 1320, "height": 2868, "displayType": "integrated"],
        ]]]
        XCTAssertEqual(DeviceMapping.builtInDisplays(in: single).count, 1)
        // Older device types do not label their displays.
        let unlabeled: [String: Any] = ["capabilities": ["displays": [["screenID": 1, "width": 1320, "height": 2868]]]]
        XCTAssertEqual(DeviceMapping.builtInDisplays(in: unlabeled), [])
        XCTAssertEqual(DeviceMapping.builtInDisplays(in: [:]), [])
    }

    func testDisplayChoiceAndSizeMatching() {
        XCTAssertEqual(DeviceDisplay.outer.builtInDisplay(in: [duoOuter, duoInner]), duoOuter)
        XCTAssertEqual(DeviceDisplay.inner.builtInDisplay(in: [duoOuter, duoInner]), duoInner)
        XCTAssertNil(DeviceDisplay.inner.builtInDisplay(in: [duoOuter]))
        XCTAssertEqual(DeviceDisplay.outer.hingeAngle, 0)
        XCTAssertEqual(DeviceDisplay.inner.hingeAngle, .pi)
        XCTAssertTrue(duoInner.matches(pixelWidth: 2007, pixelHeight: 2853))
        XCTAssertTrue(duoInner.matches(pixelWidth: 2853, pixelHeight: 2007))
        // XCTest's own image of the inner display.
        XCTAssertFalse(duoInner.matches(pixelWidth: 2006, pixelHeight: 2852))
    }
}

/// Verifies the `display:` key of a device entry.
final class DisplayConfigTests: XCTestCase {

    private func decode(_ yaml: String) throws -> CaptureConfig {
        try YAMLDecoder().decode(CaptureConfig.self, from: yaml)
    }

    func testReadsInnerAndOuterInAnyCase() throws {
        let config = try decode("""
        scheme: App
        output_dir: output
        devices:
          - simulator: iPhone Duo
            display: inner
          - simulator: Closed Duo
            display: Outer
          - simulator: iPhone 18 Pro Max
        """)
        XCTAssertEqual(config.devices.map(\.display), [.inner, .outer, nil])
        try ConfigLoader.validate(config)
        // Round trip through the encoder the CLI writes configs with.
        let reread = try decode(try YAMLEncoder().encode(config))
        XCTAssertEqual(reread.devices.map(\.display), [.inner, .outer, nil])
    }

    func testRejectsOtherValuesNamingBothChoices() {
        XCTAssertThrowsError(try decode("""
        scheme: App
        output_dir: output
        devices:
          - simulator: iPhone Duo
            display: open
        """)) { error in
            // String(describing:) of a DecodingError escapes quotes on some
            // Swift versions, so read the context the loader reports.
            let decoding = try? XCTUnwrap(error as? DecodingError)
            XCTAssertEqual(decoding.map(ConfigLoader.describe), "devices.0.display: display must be outer or inner, not 'open'")
        }
    }

    func testOneSimulatorCannotBeListedWithTwoDisplays() {
        for second in [DeviceDisplay.inner, nil] {
            let config = CaptureConfig(scheme: "App", devices: [
                DeviceConfig(simulator: "iPhone Duo", display: .outer),
                DeviceConfig(simulator: "iPhone Duo", display: second),
            ], outputDir: "output")
            XCTAssertThrowsError(try ConfigLoader.validate(config)) { error in
                let message = (error as? CLIError)?.errorDescription ?? ""
                XCTAssertTrue(message.contains("xcrun simctl create \"iPhone Duo Closed\""), message)
            }
        }
        let separate = CaptureConfig(scheme: "App", devices: [
            DeviceConfig(simulator: "iPhone Duo", display: .inner),
            DeviceConfig(simulator: "iPhone Duo Closed", display: .outer),
        ], outputDir: "output")
        XCTAssertNoThrow(try ConfigLoader.validate(separate))
    }

    func testLoaderNamesWhereABadDisplayValueIs() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("display-\(UUID().uuidString).yml")
        defer { try? FileManager.default.removeItem(at: file) }
        try """
        scheme: App
        output_dir: output
        devices:
          - simulator: iPhone 18 Pro Max
          - simulator: iPhone Duo
            display: open
        """.write(to: file, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try ConfigLoader().load(from: file.path)) { error in
            let message = (error as? CLIError)?.errorDescription ?? ""
            XCTAssertTrue(message.contains("devices.1.display: display must be outer or inner, not 'open'"), message)
        }
    }

    func testDisplayIsOnlyForIOSDevices() {
        for platform in ["watchOS", "macOS"] {
            let config = CaptureConfig(scheme: "App", devices: [DeviceConfig(simulator: "Device", platform: platform, display: .inner)], outputDir: "output")
            XCTAssertThrowsError(try ConfigLoader.validate(config), platform)
        }
        let iOS = CaptureConfig(scheme: "App", devices: [DeviceConfig(simulator: "iPhone Duo", platform: "iOS", display: .inner)], outputDir: "output")
        XCTAssertNoThrow(try ConfigLoader.validate(iOS))
    }
}

/// Verifies which size labels a device's screenshots, the manifest's
/// `deviceType` and the filename prefix, when the config picks a display.
final class DisplayLabelSizeTests: XCTestCase {

    private let profile = AppStoreScreenSize(width: 1398, height: 2034, productFamily: 1)

    private func label(_ display: DeviceDisplay?, displays: [BuiltInDisplay] = [duoOuter, duoInner],
                       runtime: (major: Int, minor: Int)? = (27, 3)) throws -> AppStoreScreenSize {
        try SimulatorManager.labelSize(profileSize: profile, builtInDisplays: displays, display: display,
                                       simulatorName: "iPhone Duo", runtimeVersion: runtime)
    }

    func testInnerLabelsTheInnerDisplay() throws {
        let size = try label(.inner)
        XCTAssertEqual(size.displayName, "iPhone Duo inner")
        XCTAssertEqual(size.screenshotDisplayType, "APP_IPHONE_DUO")
        XCTAssertEqual(try label(.outer).displayName, "iPhone Duo outer")
        XCTAssertEqual(try label(nil).displayName, "iPhone Duo outer")
    }

    func testInnerNeedsIOS273() {
        XCTAssertThrowsError(try label(.inner, runtime: (27, 1))) { error in
            let message = (error as? CLIError)?.errorDescription ?? ""
            XCTAssertTrue(message.contains("Xcode 27.3"), message)
            XCTAssertTrue(message.contains("iOS 27.1"), message)
        }
        // Outer needs no hinge, and an unknown runtime is not held against it.
        XCTAssertNoThrow(try label(.outer, runtime: (27, 1)))
        XCTAssertNoThrow(try label(.inner, runtime: nil))
        XCTAssertNoThrow(try label(.inner, runtime: (28, 0)))
    }

    func testDisplayOnAOneDisplayDeviceIsAConfigError() {
        XCTAssertThrowsError(try label(.outer, displays: [BuiltInDisplay(screenID: 1, width: 1320, height: 2868)])) { error in
            let message = (error as? CLIError)?.errorDescription ?? ""
            XCTAssertTrue(message.contains("has one"), message)
        }
    }

    func testRequestedDisplayFollowsTheConfig() {
        XCTAssertEqual(duoDevice(display: .inner).requestedBuiltInDisplay, duoInner)
        XCTAssertEqual(duoDevice(display: .outer).requestedBuiltInDisplay, duoOuter)
        XCTAssertNil(duoDevice(display: nil).requestedBuiltInDisplay)
        XCTAssertTrue(duoDevice(display: nil).hasMultipleBuiltInDisplays)
    }
}

/// Verifies the check that keeps wrong iPhone Duo images out of the output:
/// XCTest's own 2006x2852 images, the other display, and black ones.
final class DuoCaptureCheckTests: XCTestCase {

    private typealias File = (name: String, width: Int, height: Int, isBlank: Bool)

    func testAcceptsTheRequestedDisplayInEitherOrientation() {
        let files: [File] = [("a.png", 2007, 2853, false), ("b.png", 2853, 2007, false)]
        XCTAssertEqual(HostScreenshotService.problems(in: files, device: duoDevice(display: .inner)), [])
    }

    func testRejectsXCTestImagesTheOtherDisplayAndBlackOnes() {
        let files: [File] = [
            ("xctest.png", 2006, 2852, false),
            ("outer.png", 1398, 2034, false),
            ("black.png", 2007, 2853, true),
            ("fine.png", 2853, 2007, false),
        ]
        let problems = HostScreenshotService.problems(in: files, device: duoDevice(display: .inner))
        XCTAssertEqual(problems.count, 3)
        XCTAssertTrue(problems[0].hasPrefix("xctest.png is 2006x2852, not the inner display"))
        XCTAssertTrue(problems[1].hasPrefix("outer.png is 1398x2034, not the inner display"))
        XCTAssertEqual(problems[2], "black.png is entirely black")
    }

    func testWithoutADisplayEitherBuiltInDisplayIsFine() {
        let files: [File] = [("closed.png", 1398, 2034, false), ("open.png", 2853, 2007, false), ("xctest.png", 2852, 2006, false)]
        let problems = HostScreenshotService.problems(in: files, device: duoDevice(display: nil))
        XCTAssertEqual(problems, ["xctest.png is 2852x2006, which is neither built-in display (1398x2034 or 2007x2853, in either orientation)"])
    }

    func testOneDisplayDevicesAreNotChecked() {
        let phone = ResolvedDevice(simulatorName: "iPhone 18 Pro", udid: "p", deviceTypeIdentifier: "t",
                                   appStoreSize: AppStoreScreenSize(width: 1206, height: 2622, productFamily: 1))
        XCTAssertEqual(HostScreenshotService.problems(in: [("a.png", 10, 10, true)], device: phone), [])
    }

    func testMismatchErrorListsFilesAndTheFix() throws {
        let message = try XCTUnwrap(CLIError.displayCaptureMismatch(
            device: "iPhone Duo", problems: (1...7).map { "shot\($0).png is entirely black" }
        ).errorDescription)
        XCTAssertTrue(message.contains("shot5.png"))
        XCTAssertFalse(message.contains("shot6.png"))
        XCTAssertTrue(message.contains("and 2 more"))
        XCTAssertTrue(message.contains("storescreens setup"))
        XCTAssertTrue(message.contains("Xcode 27.3"))
    }
}

/// Verifies the exchange between the harness and `HostScreenshotService`.
final class HostScreenshotExchangeTests: XCTestCase {

    func testHarnessSettingsHaveAnEntryOnlyForTwoDisplayDevices() throws {
        let phone = ResolvedDevice(simulatorName: "iPhone 18 Pro Max", udid: "p", deviceTypeIdentifier: "t",
                                   appStoreSize: AppStoreScreenSize(width: 1320, height: 2868, productFamily: 1))
        let settings = CaptureOrchestrator.harnessDeviceSettings(for: [
            phone, duoDevice(display: .inner), duoDevice(display: nil, name: "Free Duo"),
        ])
        XCTAssertEqual(Set(settings.keys), ["iPhone Duo", "Free Duo"])
        let inner = try XCTUnwrap(settings["iPhone Duo"])
        XCTAssertEqual(inner["host_capture"] as? Bool, true)
        XCTAssertEqual(inner["display"] as? String, "inner")
        XCTAssertEqual(inner["hinge_angle"] as? Double, .pi)
        XCTAssertEqual(inner["display_size"] as? [Int], [2007, 2853])
        let free = try XCTUnwrap(settings["Free Duo"])
        XCTAssertEqual(free["host_capture"] as? Bool, true)
        XCTAssertNil(free["display"])
        // harness.json is written with JSONSerialization.
        XCTAssertNoThrow(try JSONSerialization.data(withJSONObject: settings, options: [.sortedKeys]))
    }

    /// The marker tells the harness a capture is answering; it exists only
    /// while one xcodebuild run is in progress.
    func testServingMarksTheDirectoryOnlyWhileTheRunLasts() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("HostScreenshotServing-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let marker = dir.appendingPathComponent(HostScreenshotService.servingMarker).path
        let staging = dir.appendingPathComponent(HostScreenshotService.stagingDirectory).path
        let service = HostScreenshotService(pollInterval: .milliseconds(10))
        let seen = try await service.serving(device: duoDevice(display: .inner), directory: dir, manager: SimulatorManager(), log: { _ in }) { () -> Bool in
            // The harness trusts the marker only while it is refreshed.
            try? await Task.sleep(for: .milliseconds(1500))
            let refreshed = (try? FileManager.default.attributesOfItem(atPath: marker))?[.modificationDate] as? Date
            return FileManager.default.fileExists(atPath: staging)
                && refreshed.map { Date().timeIntervalSince($0) < 1.5 } == true
        }
        XCTAssertTrue(seen)
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker))
        XCTAssertFalse(FileManager.default.fileExists(atPath: staging))

        // Also cleaned up when the run fails.
        struct RunFailed: Error {}
        do {
            _ = try await service.serving(device: duoDevice(display: .inner), directory: dir, manager: SimulatorManager(), log: { _ in }) { () -> Bool in
                throw RunFailed()
            }
            XCTFail("expected the run's error")
        } catch is RunFailed {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker))

        // One-display devices get no marker.
        let phone = ResolvedDevice(simulatorName: "iPhone 18 Pro", udid: "p", deviceTypeIdentifier: "t",
                                   appStoreSize: AppStoreScreenSize(width: 1206, height: 2622, productFamily: 1))
        let marked = try await service.serving(device: phone, directory: dir, manager: SimulatorManager(), log: { _ in }) {
            FileManager.default.fileExists(atPath: marker)
        }
        XCTAssertFalse(marked)
    }

    func testFindsPendingRequestsByName() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("HostScreenshotExchangeTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        for file in ["02_Detail.request", "01_Home.request", "01_Home.png", "00_Old.failed"] {
            try Data("{}".utf8).write(to: dir.appendingPathComponent(file))
        }
        XCTAssertEqual(HostScreenshotService.pendingRequests(in: dir), ["01_Home", "02_Detail"])
        let request = try JSONDecoder().decode(HostScreenshotService.Request.self, from: Data(#"{"udid":"ABC"}"#.utf8))
        XCTAssertEqual(request.udid, "ABC")
    }

    /// The generated harness has to speak the same protocol.
    func testHarnessTemplateAsksForHostScreenshotsAndMovesTheHinge() throws {
        let template = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/storescreens-cli/Resources/ScreenshotTests.swift.template")
        let source = try String(contentsOf: template, encoding: .utf8)
        for needle in [
            #"settings["devices"]"#, #"deviceSettings["host_capture"]"#, #"deviceSettings["display_size"]"#,
            #"deviceSettings["hinge_angle"]"#, #"NSSelectorFromString("hinge")"#, #"forKey: "angle""#,
            #""\(name)"# + HostScreenshotService.requestSuffix + "\"", #""\(name)"# + HostScreenshotService.failureSuffix + "\"",
            #"["udid": udid]"#, "SIMULATOR_UDID", "XCTAttachment(contentsOfFile:",
            "\"\(HostScreenshotService.servingMarker)\"",
        ] {
            XCTAssertTrue(source.contains(needle), "template lacks \(needle)")
        }
        // setDisplay runs before the app launches.
        let setDisplay = try XCTUnwrap(source.range(of: "            setDisplay()"))
        let launch = try XCTUnwrap(source.range(of: "        app.launch()"))
        XCTAssertLessThan(setDisplay.lowerBound, launch.lowerBound)
    }
}

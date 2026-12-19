import Foundation
import CoreGraphics
import ImageIO

package actor SimulatorManager {
    private let shell = ShellRunner()

    /// Cache of device type identifier → screen info, loaded from CoreSimulator profiles.
    private var profileCache: [String: DeviceScreenInfo]?

    package struct DeviceScreenInfo: Sendable {
        package let width: Int
        package let height: Int
        package let productFamily: Int
        /// Every built-in display, the boot display first
        /// (`DeviceMapping.builtInDisplays`).
        package let builtInDisplays: [BuiltInDisplay]
    }

    package init() {}

    /// Load device type profiles from CoreSimulator.
    /// Reads bundle paths from `simctl list devicetypes`, then parses each profile.plist
    /// to get screen dimensions. This is how we avoid hardcoding device names.
    package func loadDeviceTypeProfiles() async throws -> [String: DeviceScreenInfo] {
        if let cached = profileCache {
            return cached
        }

        let result = try await shell.xcrun("simctl", arguments: ["list", "devicetypes", "--json"])
        guard result.succeeded else {
            throw CLIError.xcrunFailed(result.stderr)
        }

        let data = Data(result.stdout.utf8)
        let decoded = try JSONDecoder().decode(DeviceTypeListResponse.self, from: data)

        var cache: [String: DeviceScreenInfo] = [:]
        for deviceType in decoded.devicetypes {
            if let profile = DeviceMapping.readProfile(bundlePath: deviceType.bundlePath) {
                cache[deviceType.identifier] = DeviceScreenInfo(
                    width: profile.width,
                    height: profile.height,
                    productFamily: profile.productFamily,
                    builtInDisplays: DeviceMapping.builtInDisplays(bundlePath: deviceType.bundlePath)
                )
            }
        }

        profileCache = cache
        return cache
    }

    /// Look up the App Store size for a device using its screen dimensions from the profile.
    /// Returns nil only if the profile can't be read (no Xcode, etc.).
    package func appStoreSize(for device: SimulatorDevice) async throws -> AppStoreScreenSize? {
        let profiles = try await loadDeviceTypeProfiles()
        guard let info = profiles[device.deviceTypeIdentifier] else {
            return nil
        }
        // Support iPhone (1), iPad (2), Watch (4), and Mac (6) for App Store screenshots
        guard info.productFamily == 1 || info.productFamily == 2 || info.productFamily == 4 || info.productFamily == 6 else {
            return nil
        }
        return AppStoreScreenSize(
            width: info.width,
            height: info.height,
            productFamily: info.productFamily
        )
    }

    package func listAvailableDevices(minimumRuntime: String? = nil, platform: CapturePlatform? = nil) async throws -> [SimulatorDevice] {
        let result = try await shell.xcrun("simctl", arguments: ["list", "devices", "available", "--json"])
        guard result.succeeded else {
            throw CLIError.xcrunFailed(result.stderr)
        }

        let data = Data(result.stdout.utf8)
        let decoded = try JSONDecoder().decode(SimulatorDeviceList.self, from: data)

        // Filter runtimes to only those >= the project's deployment target
        let filteredRuntimes: [String: [SimulatorDevice]]
        filteredRuntimes = decoded.devices.filter { key, _ in
            let selectedPlatform = platform ?? (minimumRuntime == nil ? nil : .iOS)
            if let selectedPlatform, !key.contains(".\(selectedPlatform.rawValue)-") { return false }
            if let minimum = minimumRuntime, let minVersion = parseRuntimeVersion(minimum) {
                guard let version = parseRuntimeVersion(fromIdentifier: key, platform: selectedPlatform ?? .iOS) else { return false }
                return version >= minVersion
            }
            return true
        }

        let allDevices = filteredRuntimes
            .sorted { $0.key > $1.key } // latest runtimes first
            .flatMap { runtime, devices in
                devices.map { device -> SimulatorDevice in
                    var device = device
                    device.runtimeIdentifier = runtime
                    return device
                }
            }
            .filter(\.isAvailable)

        // Deduplicate: keep the first (latest runtime) for each device name
        var seen = Set<String>()
        var unique: [SimulatorDevice] = []
        for device in allDevices {
            if seen.insert(device.name).inserted {
                unique.append(device)
            }
        }

        return unique.sorted { $0.name < $1.name }
    }

    /// Parse a version string like "18.0" or "26" into a comparable tuple.
    private func parseRuntimeVersion(_ version: String) -> (Int, Int)? {
        let parts = version.split(separator: ".").compactMap { Int($0) }
        guard let major = parts.first else { return nil }
        let minor = parts.count > 1 ? parts[1] : 0
        return (major, minor)
    }

    /// Extract the iOS version from a runtime identifier like
    /// "com.apple.CoreSimulator.SimRuntime.iOS-18-0" → (18, 0)
    private func parseRuntimeVersion(fromIdentifier identifier: String, platform: CapturePlatform = .iOS) -> (Int, Int)? {
        // Match "iOS-XX-Y" at the end of the identifier
        guard let range = identifier.range(of: "\(platform.rawValue)-(\\d+)-(\\d+)", options: .regularExpression) else {
            return nil
        }
        let matched = String(identifier[range])
        let parts = matched.replacingOccurrences(of: "\(platform.rawValue)-", with: "").split(separator: "-")
        guard let major = Int(parts[0]) else { return nil }
        let minor = parts.count > 1 ? Int(parts[1]) ?? 0 : 0
        return (major, minor)
    }

    package func findDevice(named name: String) async throws -> SimulatorDevice {
        let devices = try await listAvailableDevices()
        guard let device = devices.first(where: { $0.name == name }) else {
            throw CLIError.simulatorNotFound(name: name)
        }
        return device
    }

    package func resolveDevices(_ configs: [DeviceConfig]) async throws -> [ResolvedDevice] {
        // Separate macOS devices (native) from simulator devices
        let simulatorConfigs = configs.filter { !$0.isMacOS }
        let macConfigs = configs.filter { $0.isMacOS }

        var resolved: [ResolvedDevice] = []

        // Resolve simulator-based devices (iOS, iPadOS, watchOS)
        if !simulatorConfigs.isEmpty {
            let allDevices = try await listAvailableDevices()
            let profiles = try await loadDeviceTypeProfiles()

            for config in simulatorConfigs {
                guard let device = allDevices.first(where: { $0.name == config.simulator }) else {
                    throw CLIError.simulatorNotFound(name: config.simulator)
                }

                let size: AppStoreScreenSize
                if let info = profiles[device.deviceTypeIdentifier],
                   (info.productFamily == 1 || info.productFamily == 2 || info.productFamily == 4) {
                    size = AppStoreScreenSize(
                        width: info.width,
                        height: info.height,
                        productFamily: info.productFamily
                    )
                } else {
                    throw CLIError.noMatchingDeviceSize(simulatorName: config.simulator)
                }

                let platform: CapturePlatform = size.isAppleWatch ? .watchOS : .iOS
                if let configured = config.platform, CapturePlatform(configValue: configured) != platform {
                    throw CLIError.configInvalid(reason: "\(config.simulator) is a \(platform.rawValue) simulator, not \(configured)")
                }
                let builtInDisplays = profiles[device.deviceTypeIdentifier]?.builtInDisplays ?? []
                let labelSize = try Self.labelSize(
                    profileSize: size, builtInDisplays: builtInDisplays, display: config.display,
                    simulatorName: device.name, runtimeVersion: device.runtimeVersion
                )
                var companion: SimulatorDevice?
                if let name = config.companion {
                    guard platform == .watchOS else {
                        throw CLIError.configInvalid(reason: "companion is only supported for watchOS devices")
                    }
                    guard let phone = allDevices.first(where: { $0.name == name }),
                          profiles[phone.deviceTypeIdentifier]?.productFamily == 1 else {
                        throw CLIError.configInvalid(reason: "Companion '\(name)' must be an available iPhone simulator")
                    }
                    companion = phone
                }
                resolved.append(ResolvedDevice(
                    simulatorName: device.name,
                    udid: device.udid,
                    deviceTypeIdentifier: device.deviceTypeIdentifier,
                    appStoreSize: labelSize,
                    isMacOS: false,
                    platform: platform,
                    companion: companion,
                    companionScheme: config.companionScheme,
                    tests: config.tests,
                    builtInDisplays: builtInDisplays,
                    display: config.display
                ))
            }
        }

        // Resolve macOS devices (native, no simulator)
        for config in macConfigs {
            if config.display != nil {
                throw CLIError.configInvalid(reason: "display is only for simulators with two built-in displays, such as the iPhone Duo; \(config.simulator) is a Mac")
            }
            let size = Self.macScreenSize(named: config.simulator)
            resolved.append(ResolvedDevice(
                simulatorName: config.simulator,
                udid: "mac-native",
                deviceTypeIdentifier: "com.apple.platform.macosx",
                appStoreSize: size,
                isMacOS: true,
                tests: config.tests
            ))
        }

        return resolved
    }

    /// The App Store size a device's screenshots are expected to have: the
    /// size of the display `display` names, or the profile size when the
    /// config names none. Throws when `display` is set on a device with one
    /// built-in display, and when it asks for the iPhone Duo's inner display
    /// on a runtime older than iOS 27.3, whose test daemon ignores
    /// `XCUIDevice.hinge` and would leave every screenshot on the outer
    /// display. Pure, so the rules are testable without a simulator.
    package static func labelSize(
        profileSize: AppStoreScreenSize,
        builtInDisplays: [BuiltInDisplay],
        display: DeviceDisplay?,
        simulatorName: String,
        runtimeVersion: (major: Int, minor: Int)?
    ) throws -> AppStoreScreenSize {
        guard let display else { return profileSize }
        guard let chosen = display.builtInDisplay(in: builtInDisplays) else {
            throw CLIError.configInvalid(reason: "display: \(display.rawValue) is only for simulators with two built-in displays, "
                + "such as the iPhone Duo; \(simulatorName) has one. Remove display from its entry.")
        }
        if display == .inner, let version = runtimeVersion {
            let minimum = DeviceDisplay.minimumHingeRuntime
            if (version.major, version.minor) < (minimum.major, minimum.minor) {
                throw CLIError.configInvalid(reason: "display: inner opens \(simulatorName) from the UI test, which needs Xcode 27.3 or later "
                    + "and an iOS \(minimum.major).\(minimum.minor) or later simulator runtime; \(simulatorName) uses iOS \(version.major).\(version.minor). "
                    + "Install a newer iOS runtime in Xcode's Components settings, or remove display: inner to capture the outer display.")
            }
        }
        return AppStoreScreenSize(width: chosen.width, height: chosen.height, productFamily: profileSize.productFamily)
    }

    /// Boot the configured devices without re-pairing a Watch owned by another pair.
    package func bootForCapture(_ device: ResolvedDevice) async throws {
        guard !device.isMacOS else { return }
        if let companion = device.companion {
            let result = try await shell.xcrun("simctl", arguments: ["list", "pairs", "--json"])
            guard result.succeeded else { throw CLIError.xcrunFailed(result.stderr) }
            let pairs = try JSONDecoder().decode(SimulatorPairList.self, from: Data(result.stdout.utf8)).pairs
            let existing = try Self.matchingPair(watch: device.udid, phone: companion.udid, pairs: pairs)
            let pairID: String
            if let existing { pairID = existing }
            else {
                let created = try await shell.xcrun("simctl", arguments: ["pair", device.udid, companion.udid])
                guard created.succeeded else { throw CLIError.xcrunFailed(created.stderr) }
                pairID = created.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            let activated = try await shell.xcrun("simctl", arguments: ["pair_activate", pairID])
            // `pair` activates a new pair on recent runtimes, and preparation
            // may also be repeated for an already active pair.
            guard activated.succeeded || activated.stderr.contains("This pair is already active.") else {
                throw CLIError.xcrunFailed(activated.stderr)
            }
            try await boot(companion.udid)
            try await waitUntilBooted(companion.udid)
        }
        try await boot(device.udid)
        try await waitUntilBooted(device.udid)
    }

    package static func matchingPair(watch: String, phone: String, pairs: [String: SimulatorPair]) throws -> String? {
        guard let existing = pairs.first(where: { $0.value.watch.udid == watch }) else { return nil }
        guard existing.value.phone.udid == phone else {
            throw CLIError.configInvalid(reason: "The Watch is already paired with another iPhone. Use that companion or choose an unpaired Watch; existing pairs are not replaced.")
        }
        return existing.key
    }

    package func settleClones(for device: ResolvedDevice) async throws {
        try await settleClones(name: device.simulatorName, keepUDID: device.udid)
        if let companion = device.companion {
            try await settleClones(name: companion.name, keepUDID: companion.udid)
        }
    }

    /// Map a macOS device config name to its App Store screenshot size.
    /// Mac App Store requires specific pixel dimensions for screenshots.
    private static func macScreenSize(named name: String) -> AppStoreScreenSize {
        // Parse explicit dimensions from the name, e.g. "Mac 2560x1600"
        let lowered = name.lowercased()
        if lowered.contains("2880x1800") || lowered.contains("2880") {
            return AppStoreScreenSize(width: 2880, height: 1800, productFamily: 6)
        } else if lowered.contains("2560x1600") || lowered.contains("2560") {
            return AppStoreScreenSize(width: 2560, height: 1600, productFamily: 6)
        } else if lowered.contains("1440x900") || lowered.contains("1440") {
            return AppStoreScreenSize(width: 1440, height: 900, productFamily: 6)
        } else if lowered.contains("1280x800") || lowered.contains("1280") {
            return AppStoreScreenSize(width: 1280, height: 800, productFamily: 6)
        }
        // Default to Retina 13" (most common Mac App Store size)
        return AppStoreScreenSize(width: 2560, height: 1600, productFamily: 6)
    }

    /// Erase the simulator to restore a clean state.
    /// Must be called while the simulator is shut down.
    package func erase(_ udid: String) async throws {
        // Ensure simulator is shut down first
        try? await shutdown(udid)
        let result = try await shell.xcrun("simctl", arguments: ["erase", udid])
        if !result.succeeded {
            throw CLIError.simulatorBootFailed(reason: "erase failed: \(result.stderr)")
        }
    }

    /// True when a simulator named `candidate`, listed in device set `set`, is
    /// an xcodebuild-created clone of the device named `base`. `xcodebuild test`
    /// clones its destination on every run and names the clone
    /// `Clone N of <base>`; some older toolchains reused the exact base name.
    ///
    /// The exact-name form only counts inside xcodebuild's own test set
    /// (`DeviceSet.xctest`), which nothing else writes to. In the default set
    /// an exact-name match is one of the user's own simulators: Xcode creates
    /// a device of the same name for each installed runtime ("iPhone 17" on
    /// iOS 26.5 and on iOS 27.0), and treating those as clones deleted the
    /// user's other copy whenever a capture ran on one of them.
    package static func isClone(_ candidate: String, of base: String, in set: DeviceSet) -> Bool {
        if candidate.hasPrefix("Clone ") && candidate.hasSuffix(" of \(base)") { return true }
        return set == .xctest && candidate == base
    }

    /// The leftover xcodebuild clones of `name` among `devices`: clones by
    /// `isClone`, still available, and never the base device `keepUDID`
    /// itself. Pure, so the selection is testable without a simulator.
    package static func clones(
        of name: String,
        keeping keepUDID: String,
        in devices: [LocatedDevice]
    ) -> [LocatedDevice] {
        devices.filter { located in
            isClone(located.device.name, of: name, in: located.set)
                && located.device.udid != keepUDID
                && located.device.isAvailable
        }
    }

    /// Every device `simctl` lists as available in `set`, with its current
    /// state, raw: no deduplication by name and no filtering.
    /// `listAvailableDevices` is the device-resolution view (one entry per name,
    /// latest runtime); callers that track xcodebuild clones need to see every
    /// device, including the several that can share a name. Best-effort:
    /// returns [] if the set doesn't exist or simctl fails.
    package func availableDevices(in set: DeviceSet = .default) async -> [SimulatorDevice] {
        await listDevices(in: set, availableOnly: true)
    }

    /// Every device simctl lists in `set`, including ones whose runtime is no
    /// longer installed. `availableDevices` hides those, but an orphaned clone
    /// of a removed runtime still occupies the set, so anything cleaning the set
    /// up has to see it.
    package func allDevices(in set: DeviceSet = .default) async -> [SimulatorDevice] {
        await listDevices(in: set, availableOnly: false)
    }

    private func listDevices(in set: DeviceSet, availableOnly: Bool) async -> [SimulatorDevice] {
        guard set.exists else { return [] }
        let filter = availableOnly ? ["available"] : []
        let arguments = set.simctlArguments + ["list", "devices"] + filter + ["--json"]
        guard let result = try? await shell.xcrun("simctl", arguments: arguments),
              result.succeeded,
              let data = result.stdout.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(SimulatorDeviceList.self, from: data)
        else { return [] }

        return decoded.devices.values.flatMap { $0 }
    }

    /// Every available device across every set storescreens touches, each tagged
    /// with the set it lives in so callers can address it with the right
    /// `--set` argument.
    package func locatedDevices() async -> [LocatedDevice] {
        var located: [LocatedDevice] = []
        for set in DeviceSet.allCases {
            located += await availableDevices(in: set).map { LocatedDevice(device: $0, set: set) }
        }
        return located
    }

    /// Simulator clones of `name` in any device set, excluding the base `keepUDID`.
    private func currentClones(name: String, keepUDID: String) async -> [LocatedDevice] {
        Self.clones(of: name, keeping: keepUDID, in: await locatedDevices())
    }

    /// Delete the xcodebuild clones of `name` (see `isClone`), never the base
    /// `keepUDID`. xcodebuild test clones the target simulator on every run;
    /// this cleans up leftovers.
    package func deleteClonesOf(name: String, keepUDID: String) async throws {
        for clone in await currentClones(name: name, keepUDID: keepUDID) {
            try? await shutdown(clone.device.udid, in: clone.set)
            _ = try? await shell.xcrun("simctl", arguments: clone.set.simctlArguments + ["delete", clone.device.udid])
        }
    }

    /// Which devices in the xcodebuild test set are safe to delete. Pure, so the
    /// rule is testable without a simulator.
    ///
    /// Booted and mid-transition devices are spared: an `xcodebuild test` may be
    /// running right now, in this process or in another terminal, and deleting
    /// the clone out from under it kills that run. `busyUDIDs` spares the rest -
    /// devices this capture is using, and devices touched too recently to be
    /// sure they aren't a concurrent run's clone that hasn't booted yet.
    package static func sweepableTestClones(
        _ devices: [SimulatorDevice],
        sparing busyUDIDs: Set<String>
    ) -> [SimulatorDevice] {
        devices.filter { device in
            !busyUDIDs.contains(device.udid)
                && !device.isBooted
                && !isTransitional(device.state)
        }
    }

    /// Delete every idle device in the xcodebuild test set, whatever it is a
    /// clone of. Returns how many went.
    ///
    /// Nothing but `xcodebuild test` writes to `~/Library/Developer/XCTestDevices`,
    /// and it creates a fresh clone on every run, so a clone nobody is using is
    /// garbage by definition. They pile up regardless: any interrupted test run
    /// on the machine leaves one behind, not just a storescreens capture, and
    /// once the set holds a couple of dozen CoreSimulator starts refusing to
    /// create or launch new ones and every run on the machine wedges. Name-scoped
    /// cleanup (`deleteClonesOf`) cannot dig out of that, since most of the
    /// leftovers are clones of devices this capture never touches.
    ///
    /// Best-effort throughout: a delete that fails is skipped, not thrown.
    @discardableResult
    package func sweepTestClones(
        sparing keepUDIDs: Set<String> = [],
        grace: Duration = .seconds(120)
    ) async -> Int {
        let set = DeviceSet.xctest
        guard set.exists else { return 0 }
        let devices = await allDevices(in: set)
        let busy = keepUDIDs.union(devices.map(\.udid).filter { recentlyTouched($0, in: set, within: grace) })

        var deleted = 0
        for device in Self.sweepableTestClones(devices, sparing: busy) {
            let result = try? await shell.xcrun("simctl", arguments: set.simctlArguments + ["delete", device.udid])
            if result?.succeeded == true { deleted += 1 }
        }
        return deleted
    }

    /// True when the device's on-disk state changed within `grace`. A clone that
    /// another `xcodebuild test` created seconds ago can sit in `Shutdown` before
    /// it boots, which is indistinguishable from a leftover by state alone.
    private func recentlyTouched(_ udid: String, in set: DeviceSet, within grace: Duration) -> Bool {
        guard let setPath = set.path else { return false }
        let deviceDir = (setPath as NSString).appendingPathComponent(udid)
        let paths = [deviceDir, (deviceDir as NSString).appendingPathComponent("device.plist")]
        let cutoff = Date().addingTimeInterval(-Double(grace.components.seconds))

        return paths.contains { path in
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: path) else { return false }
            let dates = [attributes[.modificationDate], attributes[.creationDate]].compactMap { $0 as? Date }
            return dates.contains { $0 > cutoff }
        }
    }

    /// Delete leftover xcodebuild clones of `name` and block until CoreSimulator
    /// reports none remaining (or `timeout` elapses). Call this between
    /// consecutive `xcodebuild test` runs on the same base device. Each run
    /// clones the base; if the next run's test-runner install starts while the
    /// previous clone is still tearing down, SpringBoard rejects the launch with
    /// "Busy / Application failed preflight checks" (this is what makes the
    /// 2nd-and-later locale fail in a multi-locale capture). Waiting for the
    /// clones to fully disappear removes that race.
    /// The base device is settled too before returning: a base caught
    /// mid-transition (right after an `erase`, or a boot/shutdown cycle) is the
    /// other half of the same race, and it can hit the very first iteration.
    package func settleClones(
        name: String,
        keepUDID: String,
        timeout: Duration = .seconds(30)
    ) async throws {
        try await deleteClonesOf(name: name, keepUDID: keepUDID)
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while ContinuousClock.now < deadline {
            if await currentClones(name: name, keepUDID: keepUDID).isEmpty { break }
            try? await Task.sleep(for: .milliseconds(500))
        }
        await waitUntilSettled(keepUDID, timeout: timeout)
    }

    /// simctl states that mean CoreSimulator is mid-transition on a device.
    package static func isTransitional(_ state: String) -> Bool {
        state == "Booting" || state == "Shutting Down" || state == "Creating"
    }

    /// Block until `udid` leaves a transitional state, or `timeout` elapses.
    /// Unlike `waitUntilBooted` this never boots anything - a shut-down device
    /// is already settled, and in the xctest path xcodebuild boots the clone it
    /// creates. When the device is booted, this also waits out the rest of its
    /// boot so SpringBoard is ready before a test runner is installed.
    package func waitUntilSettled(_ udid: String, timeout: Duration = .seconds(30)) async {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while ContinuousClock.now < deadline {
            guard let device = await availableDevices().first(where: { $0.udid == udid }) else { return }
            if !Self.isTransitional(device.state) {
                if device.isBooted { try? await waitUntilBooted(udid) }
                return
            }
            try? await Task.sleep(for: .milliseconds(500))
        }
    }

    package func boot(_ udid: String) async throws {
        let result = try await shell.xcrun("simctl", arguments: ["boot", udid])
        if !result.succeeded && !result.stderr.contains("current state: Booted") {
            throw CLIError.simulatorBootFailed(reason: result.stderr)
        }
    }

    /// Require both CoreSimulator boot completion and the system UI startup
    /// notification. Neither alone proves that the application's UI is visible;
    /// Watch simple capture verifies that separately with XCUITest.
    package func waitUntilBooted(_ udid: String, springBoardTimeout: Duration = .seconds(120)) async throws {
        try await Self.waitForStartup(udid, timeout: springBoardTimeout) { arguments, timeout in
            try await self.shell.xcrun("simctl", arguments: arguments, timeout: timeout)
        }
    }

    package static func waitForStartup(
        _ udid: String,
        timeout: Duration = .seconds(120),
        pollInterval: Duration = .milliseconds(500),
        command: @Sendable ([String], Duration) async throws -> ProcessResult
    ) async throws {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        try Task.checkCancellation()
        let boot = try await command(["bootstatus", udid, "-b"], timeout)
        try Task.checkCancellation()
        guard boot.succeeded else {
            throw CLIError.simulatorBootFailed(reason: "\(udid): bootstatus failed. \(boot.stderr)")
        }
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            let result = try await command(
                ["spawn", udid, "notifyutil", "-g", "com.apple.springboard.finishedstartup"],
                ContinuousClock.now.duration(to: deadline)
            )
            try Task.checkCancellation()
            guard result.succeeded else {
                throw CLIError.simulatorBootFailed(reason: "\(udid): could not verify system UI startup. \(result.stderr)")
            }
            if Self.springBoardFinishedStartup(notifyutilOutput: result.stdout) { return }
            try await Task.sleep(for: min(pollInterval, ContinuousClock.now.duration(to: deadline)))
        }
        throw CLIError.simulatorBootFailed(reason: "\(udid): timed out waiting for system UI startup; no screenshot was accepted.")
    }

    /// Parses `notifyutil -g com.apple.springboard.finishedstartup`, which
    /// prints the name and the state value; SpringBoard sets a non-zero
    /// state once it has finished starting up.
    package static func springBoardFinishedStartup(notifyutilOutput output: String) -> Bool {
        guard let last = output.split(whereSeparator: \.isWhitespace).last, let value = UInt64(last) else {
            return false
        }
        return value != 0
    }

    package func shutdown(_ udid: String, in set: DeviceSet = .default) async throws {
        let result = try await shell.xcrun("simctl", arguments: set.simctlArguments + ["shutdown", udid])
        if !result.succeeded && !result.stderr.contains("current state: Shutdown") {
            throw CLIError.simulatorShutdownFailed(reason: result.stderr)
        }
    }

    /// Screenshot of the device's display, via `simctl io screenshot`.
    ///
    /// A device with one built-in display is captured exactly as `simctl`
    /// does by default. A device with more than one (iPhone Duo: the outer
    /// display and the inner one) needs a choice: only the display the app is
    /// on shows anything, the other one is black, and `simctl` refuses to
    /// pick between them on its own. Each built-in display is captured and
    /// the first one that is not blank wins. When every one is blank, which
    /// the iPhone Duo can be for up to a few minutes after it boots, this
    /// throws instead of saving a black image.
    package func takeScreenshot(_ udid: String, outputPath: String, in set: DeviceSet = .default) async throws {
        let screens = await integratedScreenIDs(udid, in: set)
        if screens.count > 1 {
            if try await captureFirstLitDisplay(udid, screens: screens, outputPath: outputPath, in: set) == nil {
                throw CLIError.screenshotFailed(reason: "Every built-in display of the simulator was black. "
                    + "An iPhone Duo can show only black for up to a few minutes after it boots; try again shortly.")
            }
            return
        }
        let result = try await shell.xcrun("simctl", arguments: set.simctlArguments + ["io", udid, "screenshot", outputPath])
        guard result.succeeded else {
            throw CLIError.screenshotFailed(reason: result.stderr)
        }
    }

    /// Captures `screens` in order and moves the first image that is not
    /// black to `outputPath`. Returns its screen ID, or nil when every
    /// display was black or could not be captured.
    private func captureFirstLitDisplay(
        _ udid: String, screens: [String], outputPath: String, in set: DeviceSet
    ) async throws -> String? {
        let fm = FileManager.default
        for screen in screens {
            let candidate = outputPath + ".display-\(screen).png"
            defer { try? fm.removeItem(atPath: candidate) }
            let result = try await shell.xcrun(
                "simctl", arguments: set.simctlArguments + ["io", udid, "screenshot", "--display=\(screen)", candidate],
                timeout: .seconds(30)
            )
            guard result.succeeded, !Self.isBlankImage(atPath: candidate) else { continue }
            try? fm.removeItem(atPath: outputPath)
            try fm.moveItem(atPath: candidate, toPath: outputPath)
            return screen
        }
        return nil
    }

    /// Screenshot for a UI test running on a device with two built-in
    /// displays (`HostScreenshotService`). XCTest's own screenshots of the
    /// iPhone Duo's inner display come out 2006x2852 instead of 2007x2853 and
    /// keep the panel's orientation, so a screenshot taken with them is
    /// neither the size App Store Connect requires nor upright; `simctl`
    /// returns the whole display the way it is shown.
    ///
    /// Captures `expected` when it is given, otherwise whichever built-in
    /// display is lit, and retries until the image is not black and has the
    /// expected size, for at most `timeout`. Returns nil on success and the
    /// reason otherwise; the PNG is moved to `outputPath` only on success.
    package func captureBuiltInDisplay(
        _ udid: String,
        in set: DeviceSet,
        expected: BuiltInDisplay?,
        outputPath: String,
        timeout: Duration = .seconds(120)
    ) async -> String? {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        var lastProblem = "the simulator could not be captured"
        repeat {
            if Task.isCancelled { return "capture was stopped" }
            let screens: [String]
            if let expected { screens = ["\(expected.screenID)"] } else { screens = await integratedScreenIDs(udid, in: set) }
            let candidate = outputPath + ".host-capture.png"
            if !screens.isEmpty,
               let _ = try? await captureFirstLitDisplay(udid, screens: screens, outputPath: candidate, in: set) {
                if let expected, let pixels = OutputOrganizer.pixelSize(ofImageAt: candidate),
                   !expected.matches(pixelWidth: pixels.width, pixelHeight: pixels.height) {
                    lastProblem = "screen \(expected.screenID) was \(pixels.width)x\(pixels.height), not \(expected.width)x\(expected.height)"
                } else {
                    do {
                        try? FileManager.default.removeItem(atPath: outputPath)
                        try FileManager.default.moveItem(atPath: candidate, toPath: outputPath)
                        return nil
                    } catch {
                        return "could not save \(outputPath): \(error.localizedDescription)"
                    }
                }
            } else {
                lastProblem = expected.map { "screen \($0.screenID) stayed black" }
                    ?? "every built-in display stayed black"
            }
            try? FileManager.default.removeItem(atPath: candidate)
            try? await Task.sleep(for: .seconds(1))
        } while clock.now < deadline
        return lastProblem + " (an iPhone Duo can show only black for up to a few minutes after it boots)"
    }

    /// The set that holds the device with `udid`: the default set for a
    /// device the config names, the XCTest set for one of xcodebuild's
    /// clones. Nil when neither has it.
    package nonisolated static func deviceSet(containing udid: String) -> DeviceSet? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        if FileManager.default.fileExists(atPath: home.appendingPathComponent("Library/Developer/CoreSimulator/Devices/\(udid)").path) {
            return .default
        }
        if let path = DeviceSet.xctest.path, FileManager.default.fileExists(atPath: (path as NSString).appendingPathComponent(udid)) {
            return .xctest
        }
        return nil
    }

    /// Screen IDs of the device's built-in displays, in `simctl io enumerate`
    /// order. Empty when the device can't be enumerated.
    private func integratedScreenIDs(_ udid: String, in set: DeviceSet = .default) async -> [String] {
        guard let result = try? await shell.xcrun("simctl", arguments: set.simctlArguments + ["io", udid, "enumerate"], timeout: .seconds(30)),
              result.succeeded else { return [] }
        return Self.integratedScreenIDs(fromEnumerateOutput: result.stdout)
    }

    /// Parses `simctl io enumerate` output. Each screen is a block of
    /// "Key: value" lines starting at "Screen ID:"; built-in displays have
    /// "Screen Type: Integrated" (the others are TVOut, CarPlay and the
    /// resizable scene).
    package static func integratedScreenIDs(fromEnumerateOutput output: String) -> [String] {
        var ids: [String] = []
        var currentID: String?
        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("Screen ID:") {
                currentID = line.dropFirst("Screen ID:".count).trimmingCharacters(in: .whitespaces)
            } else if line.hasPrefix("Screen Type:"), let id = currentID {
                let type = line.dropFirst("Screen Type:".count).trimmingCharacters(in: .whitespaces)
                if type == "Integrated", !ids.contains(id) { ids.append(id) }
                currentID = nil
            }
        }
        return ids
    }

    /// True when the image at `path` has no visible content: every pixel is
    /// black, which is what `simctl` returns for a display that is off.
    /// Content drawn in dark mode still has lit pixels (status bar, text),
    /// so the threshold only has to allow for compression noise. An image
    /// that can't be read is treated as blank.
    package static func isBlankImage(atPath path: String) -> Bool {
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return true }
        // Downsample: an off display is black everywhere, so a coarse grid
        // decides it without reading millions of pixels.
        let side = 64
        guard let ctx = CGContext(
            data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return true }
        ctx.interpolationQuality = .medium
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        guard let data = ctx.data else { return true }
        let bytes = data.bindMemory(to: UInt8.self, capacity: side * side * 4)
        for i in stride(from: 0, to: side * side * 4, by: 4) where max(bytes[i], bytes[i + 1], bytes[i + 2]) > 2 {
            return false
        }
        return true
    }

    package func install(_ udid: String, appPath: String) async throws {
        let result = try await shell.xcrun("simctl", arguments: ["install", udid, appPath])
        guard result.succeeded else {
            throw CLIError.installFailed(reason: result.stderr)
        }
    }

    package func launch(_ udid: String, bundleId: String, arguments: [String] = []) async throws {
        let args = ["launch", udid, bundleId] + arguments
        let result = try await shell.xcrun("simctl", arguments: args)
        guard result.succeeded else {
            throw CLIError.launchFailed(reason: result.stderr)
        }
    }

    package func terminate(_ udid: String, bundleId: String) async throws {
        let result = try await shell.xcrun("simctl", arguments: ["terminate", udid, bundleId])
        // Ignore errors - app may have already exited
        _ = result
    }

    /// Set the simulator's appearance (light or dark mode).
    /// Does not require a reboot - takes effect immediately.
    package func setAppearance(_ appearance: String, udid: String) async throws {
        let style = appearance.lowercased() == "dark" ? "dark" : "light"
        let result = try await shell.xcrun("simctl", arguments: ["ui", udid, "appearance", style])
        if !result.succeeded {
            throw CLIError.appearanceSetFailed(reason: result.stderr)
        }
    }

    /// Override the simulator status bar for clean screenshots.
    /// Uses `xcrun simctl status_bar <udid> override` with the given arguments.
    package func overrideStatusBar(_ udid: String, arguments: String, in set: DeviceSet = .default) async throws {
        let args = set.simctlArguments + ["status_bar", udid, "override"]
            + arguments.split(separator: " ").map(String.init)
        let result = try await shell.xcrun("simctl", arguments: args)
        if !result.succeeded {
            throw CLIError.statusBarFailed(reason: result.stderr)
        }
    }

    /// Clear the status bar override, restoring the default status bar.
    package func clearStatusBar(_ udid: String) async throws {
        let result = try await shell.xcrun("simctl", arguments: ["status_bar", udid, "clear"])
        // Ignore errors - may not have been overridden
        _ = result
    }

    /// Disable the hardware keyboard in the simulator so software keyboard appears.
    /// This is critical for UI tests that use typeText() - without this, XCUITest
    /// fails with "Neither element nor any descendant has keyboard focus".
    package func disableHardwareKeyboard(_ udid: String) async throws {
        let prefsPath = NSHomeDirectory()
            .appending("/Library/Developer/CoreSimulator/Devices/\(udid)/data/Library/Preferences/com.apple.Preferences.plist")
        // Create the plist if it doesn't exist
        if !FileManager.default.fileExists(atPath: prefsPath) {
            _ = try await shell.run("/usr/bin/plutil", arguments: [
                "-create", "binary1", prefsPath
            ])
        }
        _ = try await shell.run("/usr/bin/plutil", arguments: [
            "-replace", "KeyboardConnectHardwareKeyboard", "-bool", "NO", prefsPath
        ])
    }

    /// Set the simulator's language and locale by modifying its .GlobalPreferences.plist.
    /// Requires a reboot for changes to take effect.
    package func setLocale(_ locale: String, udid: String) async throws {
        let prefsPath = NSHomeDirectory()
            .appending("/Library/Developer/CoreSimulator/Devices/\(udid)/data/Library/Preferences/.GlobalPreferences.plist")

        // Parse locale: "en-US" → language="en", locale="en_US"
        // "ja" → language="ja", locale="ja"
        let parts = locale.split(separator: "-", maxSplits: 1)
        let language = String(parts[0])
        let appleLocale = locale.replacingOccurrences(of: "-", with: "_")

        // Set AppleLocale
        let localeResult = try await shell.run("/usr/bin/plutil", arguments: [
            "-replace", "AppleLocale", "-string", appleLocale, prefsPath
        ])
        if !localeResult.succeeded {
            throw CLIError.localeSetFailed(reason: localeResult.stderr)
        }

        // Set AppleLanguages
        let langResult = try await shell.run("/usr/bin/plutil", arguments: [
            "-replace", "AppleLanguages", "-json", "[\"\(language)\"]", prefsPath
        ])
        if !langResult.succeeded {
            throw CLIError.localeSetFailed(reason: langResult.stderr)
        }

        // Reboot for changes to take effect
        try? await shutdown(udid)
        try await boot(udid)
        try await waitUntilBooted(udid)
    }
}

// MARK: - simctl devicetypes JSON model

private struct DeviceTypeListResponse: Codable {
    let devicetypes: [DeviceTypeEntry]

    struct DeviceTypeEntry: Codable {
        let name: String
        let bundlePath: String
        let identifier: String
    }
}

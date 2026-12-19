import Foundation

/// Takes screenshots on the Mac for a UI test running on a device with two
/// built-in displays (the iPhone Duo).
///
/// XCTest's screenshots of the iPhone Duo's inner display come out 2006x2852,
/// one pixel short of the 2007x2853 App Store Connect requires, and they keep
/// the panel's orientation, so an app laid out wider than tall is saved
/// sideways. `simctl io screenshot` returns the whole display the way it is
/// shown. So for these devices the generated harness asks for each
/// screenshot instead of saving its own: it writes `<name>.request` into the
/// device's screenshot cache directory, containing the UDID it runs on (the
/// base device or one of xcodebuild's clones), and waits for `<name>.png`, or
/// for `<name>.failed` with the reason. This service answers those requests
/// during one xcodebuild run. While it does, it refreshes the modification
/// date of `servingMarker` in the directory every second. The harness asks
/// only when that date is recent and otherwise saves XCTest's own screenshot,
/// so tests run from Xcode outside a capture never wait, even when an
/// interrupted capture (Ctrl-C) left the marker and its settings behind.
package struct HostScreenshotService: Sendable {

    /// What the harness writes into a request file.
    package struct Request: Codable, Sendable, Equatable {
        /// `SIMULATOR_UDID` in the test runner: the simulator to capture.
        package let udid: String
    }

    /// File name suffixes of the exchange, next to the PNG.
    package static let requestSuffix = ".request"
    package static let failureSuffix = ".failed"
    /// Refreshed every `heartbeatInterval` while requests are answered.
    package static let servingMarker = ".storescreens-host-capture"
    package static let heartbeatInterval: Duration = .seconds(1)
    /// Subdirectory where screenshots are captured before being renamed into
    /// place. On the same volume as the PNGs, so the rename is atomic, and
    /// not listed by the harness, the live watcher or the organizer, which
    /// read only the directory's own `.png` files.
    package static let stagingDirectory = ".host-staging"

    package let pollInterval: Duration

    package init(pollInterval: Duration = .milliseconds(200)) {
        self.pollInterval = pollInterval
    }

    /// Runs `body`, one xcodebuild run, while answering requests in
    /// `directory` for `device`. Stops, and waits for an answer in progress to
    /// finish, before returning, so no answer from this run lands in the
    /// directory of the next one (a retry, the next locale or appearance).
    /// Devices with one built-in display get no requests, and `body` runs
    /// alone.
    package func serving<T: Sendable>(
        device: ResolvedDevice,
        directory: URL,
        manager: SimulatorManager,
        log: @escaping @Sendable (String) async -> Void,
        _ body: () async throws -> T
    ) async throws -> T {
        guard device.hasMultipleBuiltInDisplays else { return try await body() }
        let fm = FileManager.default
        let expected = device.requestedBuiltInDisplay
        let marker = directory.appendingPathComponent(Self.servingMarker)
        let staging = directory.appendingPathComponent(Self.stagingDirectory, isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        fm.createFile(atPath: marker.path, contents: nil)
        let interval = pollInterval
        // Separate from the answer loop, so a slow answer never lets the
        // marker go stale while the run is still going.
        let heartbeat = Task {
            while !Task.isCancelled {
                try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: marker.path)
                try? await Task.sleep(for: Self.heartbeatInterval)
            }
        }
        let loop = Task {
            while !Task.isCancelled {
                // Answering deletes the request, so a name asked for again
                // (a retry inside the test, or a test that saves it twice) is
                // answered again.
                for name in Self.pendingRequests(in: directory) where !Task.isCancelled {
                    await answer(name, in: directory, staging: staging, expected: expected, manager: manager, log: log)
                }
                try? await Task.sleep(for: interval)
            }
        }
        func stop() async {
            heartbeat.cancel()
            loop.cancel()
            await heartbeat.value
            await loop.value
            try? fm.removeItem(at: marker)
            try? fm.removeItem(at: staging)
        }
        do {
            let result = try await body()
            await stop()
            return result
        } catch {
            await stop()
            throw error
        }
    }

    /// Names (without suffix) of the request files in `directory`, sorted.
    package static func pendingRequests(in directory: URL) -> [String] {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return files.filter { $0.hasSuffix(requestSuffix) }
            .map { String($0.dropLast(requestSuffix.count)) }
            .sorted()
    }

    private func answer(
        _ name: String,
        in directory: URL,
        staging: URL,
        expected: BuiltInDisplay?,
        manager: SimulatorManager,
        log: @escaping @Sendable (String) async -> Void
    ) async {
        let requestURL = directory.appendingPathComponent(name + Self.requestSuffix)
        let failureURL = directory.appendingPathComponent(name + Self.failureSuffix)
        defer { try? FileManager.default.removeItem(at: requestURL) }

        guard let data = try? Data(contentsOf: requestURL),
              let request = try? JSONDecoder().decode(Request.self, from: data),
              !request.udid.isEmpty else {
            try? "the request did not name a simulator".write(to: failureURL, atomically: true, encoding: .utf8)
            return
        }
        guard let set = SimulatorManager.deviceSet(containing: request.udid) else {
            try? "simulator \(request.udid) was not found".write(to: failureURL, atomically: true, encoding: .utf8)
            return
        }
        // Captured in the staging subdirectory, then renamed into place.
        let staged = staging.appendingPathComponent("\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: staged) }
        let problem = await manager.captureBuiltInDisplay(
            request.udid, in: set, expected: expected, outputPath: staged.path
        )
        // The xcodebuild run that asked is over; nobody waits for the answer.
        if Task.isCancelled { return }
        if let problem {
            await log("Screenshot \(name) failed: \(problem)")
            try? problem.write(to: failureURL, atomically: true, encoding: .utf8)
            return
        }
        let final = directory.appendingPathComponent(name + ".png")
        do {
            try? FileManager.default.removeItem(at: final)
            try FileManager.default.moveItem(at: staged, to: final)
        } catch {
            try? "could not save the screenshot: \(error.localizedDescription)"
                .write(to: failureURL, atomically: true, encoding: .utf8)
        }
    }

    // MARK: - Checking the result

    /// Problems with the screenshots a device with two built-in displays
    /// produced, one line per file; empty when every file is fine. A file
    /// must show a whole built-in display (in either orientation), the one
    /// `device.display` names when it names one, and must not be black.
    /// XCTest's own images of the inner display (2006x2852) fail the size
    /// check, so a harness that does not ask for host screenshots is caught
    /// here instead of producing mislabeled, unusable files.
    package static func problems(
        in files: [(name: String, width: Int, height: Int, isBlank: Bool)],
        device: ResolvedDevice
    ) -> [String] {
        guard device.hasMultipleBuiltInDisplays else { return [] }
        let expected = device.requestedBuiltInDisplay
        let sizes = device.builtInDisplays.map { "\($0.width)x\($0.height)" }.joined(separator: " or ")
        return files.compactMap { file in
            if let expected, let display = device.display {
                if !expected.matches(pixelWidth: file.width, pixelHeight: file.height) {
                    return "\(file.name) is \(file.width)x\(file.height), not the \(display.rawValue) display "
                        + "(\(expected.width)x\(expected.height) or \(expected.height)x\(expected.width))"
                }
            } else if !device.builtInDisplays.contains(where: { $0.matches(pixelWidth: file.width, pixelHeight: file.height) }) {
                return "\(file.name) is \(file.width)x\(file.height), which is neither built-in display (\(sizes), in either orientation)"
            }
            if file.isBlank {
                return "\(file.name) is entirely black"
            }
            return nil
        }
    }
}

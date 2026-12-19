import MCP
import Foundation
import StorescreensCore

// MARK: - Async Task Store

/// Tracks in-progress and completed capture tasks.
/// `capture` starts a background task and returns the taskId immediately.
/// `get_capture_status` polls this store for live progress.
actor AsyncTaskStore {
    static let shared = AsyncTaskStore()

    enum TaskState {
        case running(startedAt: Date, lastEventAt: Date, totalEventCount: Int, events: [String], logDir: String?)
        case completed(captureId: String, summary: String, isError: Bool)
        case failed(error: String, events: [String])
    }

    private var tasks: [String: TaskState] = [:]

    func start(taskId: String) -> Bool {
        if tasks.values.contains(where: { if case .running = $0 { return true }; return false }) { return false }
        let now = Date()
        tasks[taskId] = .running(startedAt: now, lastEventAt: now, totalEventCount: 0, events: [], logDir: nil)
        return true
    }

    func setLogDir(taskId: String, logDir: String) {
        guard case .running(let start, let lastEvent, let count, let events, _) = tasks[taskId] else { return }
        tasks[taskId] = .running(startedAt: start, lastEventAt: lastEvent, totalEventCount: count, events: events, logDir: logDir)
    }

    func appendEvent(taskId: String, line: String) {
        guard case .running(let start, _, let count, var events, let logDir) = tasks[taskId] else { return }
        events.append(line)
        tasks[taskId] = .running(startedAt: start, lastEventAt: Date(), totalEventCount: count + 1, events: events, logDir: logDir)
    }

    func complete(taskId: String, captureId: String, summary: String, isError: Bool) {
        tasks[taskId] = .completed(captureId: captureId, summary: summary, isError: isError)
    }

    func fail(taskId: String, error: String) {
        let events: [String]
        if case .running(_, _, _, let e, _) = tasks[taskId] { events = e } else { events = [] }
        tasks[taskId] = .failed(error: error, events: events)
    }

    func state(_ taskId: String) -> TaskState? { tasks[taskId] }
}

// MARK: - Result Cache

/// In-memory store for completed capture results (manifests).
/// Lets `get_capture_result` fetch the full manifest on demand.
actor ResultCache {
    static let shared = ResultCache()

    struct Entry {
        let manifest: CaptureManifest
        let outputDir: URL
        let events: [String]
        let capturedAt: Date
    }

    private var captures: [String: Entry] = [:]
    private let maxEntries = 5

    func store(id: String, entry: Entry) {
        captures[id] = entry
        if captures.count > maxEntries {
            let oldest = captures.min { $0.value.capturedAt < $1.value.capturedAt }?.key
            if let key = oldest { captures.removeValue(forKey: key) }
        }
    }

    func get(id: String) -> Entry? { captures[id] }
}

// MARK: - Server

@main
struct StorescreensMCP {
    static func main() async throws {
        let server = Server(
            name: "storescreens",
            version: storescreensVersion,
            capabilities: Server.Capabilities(tools: .init(listChanged: false))
        )

        await server.withMethodHandler(ListTools.self) { _ in
            .init(tools: Self.tools)
        }

        await server.withMethodHandler(CallTool.self) { params in
            await Self.handle(params, server: server)
        }

        let transport = StdioTransport()
        try await server.start(transport: transport)
        await server.waitUntilCompleted()
    }

    // MARK: - Tool Definitions

    static let tools: [Tool] = baseTools

    static let baseTools: [Tool] = [
        Tool(
            name: "capture",
            description: """
            Run App Store screenshot capture. Boots simulators, runs UI tests, and collects screenshots.
            Returns a taskId immediately. Poll get_capture_status(task_id) until completion, then \
            call get_capture_result(capture_id) for the full manifest and screenshot paths.
            """,
            inputSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "config_path": .object([
                        "type": .string("string"),
                        "description": .string("Path to storescreens.yml (default: storescreens.yml)"),
                    ]),
                    "directory": .object([
                        "type": .string("string"),
                        "description": .string("Working directory to run capture from (default: current directory)"),
                    ]),
                    "derived_data_path": .object([
                        "type": .string("string"),
                        "description": .string("Persistent DerivedData directory for faster incremental builds. Reused across runs; overrides storescreens.yml."),
                    ]),
                    "locales": .object([
                        "type": .string("array"), "items": .object(["type": .string("string")]),
                        "description": .string("Limit the run to these locales while preserving other captures."),
                    ]),
                    "appearances": .object([
                        "type": .string("array"), "items": .object(["type": .string("string")]),
                        "description": .string("Limit the run to light or dark while preserving other captures."),
                    ]),
                    "only": .object([
                        "type": .string("string"),
                        "description": .string("Comma-separated screenshot name prefixes to recapture; preserve other names."),
                    ]),
                    "no_parallel": .object(["type": .string("boolean"), "description": .string("Run one device at a time.")]),
                    "retries": .object(["type": .string("integer"), "minimum": .int(0), "description": .string("Additional attempts after a failed run; default 1.")]),
                ]),
            ])
        ),
        Tool(
            name: "get_capture_status",
            description: """
            Poll the status of a running or completed capture. Returns live progress events \
            while running, or the final summary when done. Call repeatedly until status is \
            'completed' or 'failed'. Use the taskId returned by capture.
            """,
            inputSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "task_id": .object([
                        "type": .string("string"),
                        "description": .string("The taskId returned by the capture tool"),
                    ]),
                ]),
                "required": .array([.string("task_id")]),
            ])
        ),
        Tool(
            name: "get_capture_result",
            description: """
            Retrieve the full manifest and event log from a completed capture. \
            Use the captureId from get_capture_status once the capture is done.
            """,
            inputSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "capture_id": .object([
                        "type": .string("string"),
                        "description": .string("The captureId returned by the capture tool"),
                    ]),
                ]),
                "required": .array([.string("capture_id")]),
            ])
        ),
        Tool(
            name: "check",
            description: """
            Scan Swift source files for issues that will cause screenshot capture to fail or produce \
            incorrect results. Returns structured findings grouped by severity (error/warning), with \
            file path and line number. Errors block capture; warnings should be reviewed.
            """,
            inputSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "directory": .object([
                        "type": .string("string"),
                        "description": .string("Directory to scan (default: current directory)"),
                    ]),
                    "config_path": .object([
                        "type": .string("string"),
                        "description": .string("Path to storescreens.yml for device context (default: storescreens.yml)"),
                    ]),
                ]),
            ])
        ),
        Tool(
            name: "list_simulators",
            description: """
            List available iOS simulators, and watchOS simulators when include_watch is true. \
            Grouped by App Store slot. Use these names in the devices section of storescreens.yml. \
            An iPhone Duo also lists its two displays; set display: inner on its device entry to \
            capture the inner one.
            """,
            inputSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "include_watch": .object([
                        "type": .string("boolean"),
                        "description": .string("Include Apple Watch simulators (default: false)."),
                    ]),
                ]),
            ])
        ),
        Tool(
            name: "list_screenshots",
            description: """
            List screenshots from the last capture run. Returns device, App Store slot, name, and \
            file path for each screenshot. Use get_screenshot to view a specific image.
            """,
            inputSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "output_dir": .object([
                        "type": .string("string"),
                        "description": .string("Output directory (default: storescreens-output)"),
                    ]),
                ]),
            ])
        ),
        Tool(
            name: "get_screenshot",
            description: "Load and display a screenshot by file path. Returns the image inline.",
            inputSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "path": .object([
                        "type": .string("string"),
                        "description": .string("Absolute or relative path to the PNG file"),
                    ]),
                ]),
                "required": .array([.string("path")]),
            ])
        ),
        Tool(
            name: "take_screenshot",
            description: """
            Capture the current screen of a running iOS or watchOS simulator and return the image inline. \
            Use this for quick visual checks during UI development - not for full App Store screenshot capture. \
            If no simulator or udid is given, uses the first booted simulator.
            """,
            inputSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "simulator": .object([
                        "type": .string("string"),
                        "description": .string("Simulator name (e.g. \"iPhone 18 Pro\"). Ignored if udid is given."),
                    ]),
                    "udid": .object([
                        "type": .string("string"),
                        "description": .string("Simulator UDID. Use instead of simulator name for precision."),
                    ]),
                    "boot": .object([
                        "type": .string("boolean"),
                        "description": .string("Boot the simulator if not already running. Default: false."),
                    ]),
                ]),
            ])
        ),
        Tool(
            name: "read_config",
            description: "Read storescreens.yml and return it as a structured JSON object.",
            inputSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "config_path": .object([
                        "type": .string("string"),
                        "description": .string("Path to config file (default: storescreens.yml)"),
                    ]),
                ]),
            ])
        ),
        Tool(
            name: "write_config",
            description: """
            Create or update storescreens.yml. Accepts a JSON object with any subset of config fields. \
            Merges with existing config if the file already exists.
            """,
            inputSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "config_path": .object([
                        "type": .string("string"),
                        "description": .string("Path to config file (default: storescreens.yml)"),
                    ]),
                    "scheme": .object(["type": .string("string"), "description": .string("Xcode scheme name")]),
                    "project": .object(["type": .string("string"), "description": .string(".xcodeproj path")]),
                    "workspace": .object(["type": .string("string"), "description": .string(".xcworkspace path")]),
                    "devices": .object([
                        "type": .string("array"),
                        "description": .string("Array of device objects with simulator, optional platform (iOS, watchOS, macOS), companion (an iPhone simulator for watchOS), companion_scheme (its iOS app scheme), tests (per-device test selectors), and display (outer or inner, for the iPhone Duo; inner needs Xcode 27.3 and an iOS 27.3 or later runtime). Replaces the existing devices list."),
                    ]),
                    "output_dir": .object(["type": .string("string"), "description": .string("Output directory")]),
                    "test_target": .object(["type": .string("string"), "description": .string("UI test target name")]),
                    "test_class": .object(["type": .string("string"), "description": .string("Test class name (default: ScreenshotTests)")]),
                    "appearances": .object(["type": .string("array"), "description": .string("e.g. [\"light\", \"dark\"]")]),
                    "locales": .object(["type": .string("array"), "description": .string("e.g. [\"en-US\", \"ja\"]")]),
                    "derived_data_path": .object(["type": .string("string"), "description": .string("Persistent DerivedData directory for faster incremental builds. Reused across runs.")]),
                    "code_signing_allowed": .object(["type": .string("boolean"), "description": .string("Keep simulator signing for apps that require Keychain or app-group entitlements. Default: false.")]),
                    "result_bundle_dir": .object(["type": .string("string"), "description": .string("Keep original .xcresult bundles in unique per-run directories.")]),
                    "screenshots": .object(["type": .string("array"), "items": .object(["type": .string("string")])]),
                    "launch_arguments": .object(["type": .string("array"), "items": .object(["type": .string("string")])]),
                    "screenshot_appearances": .object(["type": .string("object"), "additionalProperties": .object(["type": .string("string")])]),
                ]),
            ])
        ),
    ]

    // MARK: - Dispatch

    static func handle(_ params: CallTool.Parameters, server: Server) async -> CallTool.Result {
        do {
            switch params.name {
            case "capture":             return try await handleCapture(params)
            case "get_capture_status":  return await handleGetCaptureStatus(params)
            case "get_capture_result":  return try await handleGetCaptureResult(params)
            case "check":             return try await handleCheck(params)
            case "list_simulators":   return try await handleListSimulators(params)
            case "list_screenshots":  return try handleListScreenshots(params)
            case "get_screenshot":    return try handleGetScreenshot(params)
            case "take_screenshot":   return try await handleTakeScreenshot(params)
            case "read_config":       return try handleReadConfig(params)
            case "write_config":      return try handleWriteConfig(params)
            default:
                return .init(content: [.text("Unknown tool: \(params.name)")], isError: true)
            }
        } catch {
            return .init(content: [.text("Error: \(error.localizedDescription)")], isError: true)
        }
    }

    // MARK: - capture (non-blocking)

    static func handleCapture(_ params: CallTool.Parameters) async throws -> CallTool.Result {
        let taskId = String(UUID().uuidString.prefix(8).lowercased())
        guard await AsyncTaskStore.shared.start(taskId: taskId) else {
            return .init(content: [.text("Another capture is already running. Poll get_capture_status until it finishes.")], isError: true)
        }
        let configPath = params.arguments?["config_path"]?.stringValue ?? "storescreens.yml"
        let locales = params.arguments?["locales"]?.arrayValue?.compactMap(\.stringValue) ?? []
        let appearances = params.arguments?["appearances"]?.arrayValue?.compactMap(\.stringValue) ?? []
        let only = params.arguments?["only"]?.stringValue
        let noParallel = params.arguments?["no_parallel"]?.boolValue ?? false
        let retries = params.arguments?["retries"]?.intValue ?? 1
        let scope = CaptureScope(locales: locales, appearances: appearances, someScreenshotsOnly: only != nil)
        var captureConfig: CaptureConfig
        do {
            guard retries >= 0 else { throw CLIError.configInvalid(reason: "retries must be nonnegative") }
            guard only.map({ !$0.split(separator: ",").isEmpty }) ?? true else {
                throw CLIError.configInvalid(reason: "only requires a screenshot prefix")
            }
            if let dir = params.arguments?["directory"]?.stringValue {
                guard FileManager.default.changeCurrentDirectoryPath(dir) else { throw CLIError.configNotFound(path: dir) }
            }
            captureConfig = try ConfigLoader().load(from: configPath)
            if !locales.isEmpty { captureConfig.locales = locales }
            if !appearances.isEmpty { captureConfig.appearances = appearances }
            if let ddp = params.arguments?["derived_data_path"]?.stringValue {
                captureConfig.derivedDataPath = (ddp as NSString).expandingTildeInPath
            }
            guard captureConfig.project != nil || captureConfig.workspace != nil else { throw CLIError.noProjectOrWorkspace }
        } catch {
            await AsyncTaskStore.shared.fail(taskId: taskId, error: error.localizedDescription)
            throw error
        }

        // Run capture in background - returns taskId immediately so clients can poll.
        Task {
            actor EventCollector {
                private(set) var events: [String] = []
                func append(_ line: String) { events.append(line) }
            }
            let collector = EventCollector()
            let orchestrator = CaptureOrchestrator()

            do {
                let result = try await orchestrator.run(
                    config: captureConfig, noParallel: noParallel, retries: retries, only: only, scope: scope
                ) { event in
                    switch event {
                    case .phase(let msg):
                        // Internal log dir signal - store for status polling, don't surface as an event
                        if msg.hasPrefix("logDir:") {
                            let logDir = String(msg.dropFirst("logDir:".count))
                            await AsyncTaskStore.shared.setLogDir(taskId: taskId, logDir: logDir)
                            return
                        }
                        let line = "● \(msg)"
                        await collector.append(line)
                        await AsyncTaskStore.shared.appendEvent(taskId: taskId, line: line)
                    case .deviceLog(_, let msg):
                        let line = "  \(msg)"
                        await collector.append(line)
                        await AsyncTaskStore.shared.appendEvent(taskId: taskId, line: line)
                    case .screenshotCaptured(let device, let slot, let name, _):
                        let line = "  ✓ \(device) [\(slot)] \(name)"
                        await collector.append(line)
                        await AsyncTaskStore.shared.appendEvent(taskId: taskId, line: line)
                    case .deviceCompleted(let device, let count):
                        let line = "✓ \(device): \(count) screenshot\(count == 1 ? "" : "s")"
                        await collector.append(line)
                        await AsyncTaskStore.shared.appendEvent(taskId: taskId, line: line)
                    case .deviceFailed(let device, let error):
                        let line = "✗ \(device) failed: \(error)"
                        await collector.append(line)
                        await AsyncTaskStore.shared.appendEvent(taskId: taskId, line: line)
                    case .preflightFinding(let rule, _, let message):
                        let line = "⚑ check:\(rule) - \(message)"
                        await collector.append(line)
                        await AsyncTaskStore.shared.appendEvent(taskId: taskId, line: line)
                    }
                }

                let events = await collector.events

                // Store full result for on-demand retrieval
                let captureId = String(UUID().uuidString.prefix(8).lowercased())
                await ResultCache.shared.store(id: captureId, entry: .init(
                    manifest: result.manifest,
                    outputDir: result.outputDir,
                    events: events,
                    capturedAt: Date()
                ))

                let totalScreenshots = result.manifest.devices.reduce(0) { $0 + $1.screenshots.count }
                var seenLines = Set<String>()
                let deviceLines = result.manifest.devices.compactMap { device -> String? in
                    let line = "  \(device.simulatorName) [\(device.deviceType)]: \(device.screenshots.count) screenshot\(device.screenshots.count == 1 ? "" : "s")"
                    return seenLines.insert(line).inserted ? line : nil
                }
                let didFail = totalScreenshots == 0
                let summary = """
                \(didFail ? "⚠️  0 screenshots collected." : "Capture complete.") captureId: \(captureId)

                \(deviceLines.joined(separator: "\n"))

                Total: \(totalScreenshots) screenshot\(totalScreenshots == 1 ? "" : "s")
                Output: \(result.outputDir.path)
                \(didFail ? "Log: \(result.outputDir.appendingPathComponent("logs").path)" : "Preview: \(result.outputDir.appendingPathComponent("preview.html").path)")

                \(events.filter { isMeaningfulEvent($0) }.joined(separator: "\n"))
                """
                await AsyncTaskStore.shared.complete(taskId: taskId, captureId: captureId, summary: summary, isError: didFail)

            } catch {
                await AsyncTaskStore.shared.fail(taskId: taskId, error: error.localizedDescription)
            }
        }

        return .init(content: [.text("""
        Capture started. taskId: \(taskId)

        Poll for progress with get_capture_status(task_id: "\(taskId)")
        Poll every 30 seconds during the build phase. Once get_capture_status reports "Wait 5 seconds", switch to 5-second polls until status is 'completed' or 'failed'.
        """)], isError: false)
    }

    // MARK: - Event filtering

    /// Returns true for structured storescreens events (●, ✓, ✗) and meaningful xcodebuild
    /// transitions. Filters out raw xcodebuild noise: `cd /path`, `builtin-copy`, `SwiftCompile`,
    /// `ScanDependencies`, `MkDir`, `Touch`, etc.
    static func isMeaningfulEvent(_ line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces)
        // Always keep structured storescreens lines (⚠️ = test failure with message+location)
        if t.hasPrefix("●") || t.hasPrefix("✓") || t.hasPrefix("✗") || t.hasPrefix("⚑") || t.hasPrefix("⚠️") { return true }
        // Keep meaningful xcodebuild transitions
        let keepPrefixes = ["Testing started", "Test case ", "Test suite ", "** TEST", "** BUILD"]
        if keepPrefixes.contains(where: { t.hasPrefix($0) }) { return true }
        // Keep xcodebuild errors, fatal failures, and screenshot progress markers
        let keepContains = ["xcodebuild: error:", "Could not resolve package dependencies",
                            "Couldn't update repository", "fatalError", "[📸]"]
        if keepContains.contains(where: { t.contains($0) }) { return true }
        // Drop everything else (cd, builtin-*, SwiftCompile, ScanDependencies, MkDir, Copy, Touch, etc.)
        return false
    }

    // MARK: - Device log scanning

    /// Error patterns that indicate a device capture has failed hard.
    /// Applied to individual lines in the per-device xcodebuild log files.
    static let deviceLogErrorPatterns: [String] = [
        "xcodebuild: error:",
        "** BUILD FAILED **",
        "** TEST FAILED **",
        "Could not resolve package dependencies",
        "fatalError",
        "error: Could not resolve",
        "Couldn't update repository",
    ]

    /// Scan per-device log files in `logDir` for known failure patterns.
    /// Returns an array of (deviceLabel, errorSnippet) for each failed device found.
    /// When a `** TEST FAILED **` line is found, also collects any `⚠️  Test failure:` lines
    /// that follow it (emitted by xcresult parsing) to include the specific assertion message.
    static func scanDeviceLogs(logDir: String) -> [(device: String, error: String)] {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(atPath: logDir) else { return [] }
        let logFiles = files.filter { $0.hasPrefix("test-") && $0.hasSuffix(".log") && !$0.hasPrefix("test-debug-") }

        var results: [(device: String, error: String)] = []
        for filename in logFiles {
            let path = (logDir as NSString).appendingPathComponent(filename)
            guard let content = try? String(contentsOfFile: path, encoding: .utf8) else { continue }

            let udidPrefix = filename
                .replacingOccurrences(of: "test-", with: "")
                .replacingOccurrences(of: ".log", with: "")

            let lines = content.components(separatedBy: "\n")

            // Find the first hard-failure line
            guard let failIdx = lines.firstIndex(where: { line in
                let t = line.trimmingCharacters(in: .whitespaces)
                return deviceLogErrorPatterns.contains(where: { t.contains($0) })
            }) else { continue }

            let failLine = lines[failIdx].trimmingCharacters(in: .whitespaces)

            // Collect any xcresult-derived assertion details that follow the failure line
            let detailLines = lines[(failIdx + 1)...].prefix(10)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { $0.hasPrefix("⚠️") }

            let errorSnippet = detailLines.isEmpty
                ? failLine
                : failLine + "\n" + detailLines.joined(separator: "\n")

            results.append((device: udidPrefix, error: errorSnippet))
        }
        return results
    }

    // MARK: - Staging log tail

    /// Returns the last `maxLines` lines of each per-device log file in `logDir`.
    /// Used to surface "build finished, tests running" context when xcodebuild goes silent.
    static func tailDeviceLogs(logDir: String, maxLines: Int = 5) -> String {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(atPath: logDir) else { return "" }
        let logFiles = files
            .filter { $0.hasPrefix("test-") && $0.hasSuffix(".log") && !$0.hasPrefix("test-debug-") }
            .sorted()

        var sections: [String] = []
        for filename in logFiles {
            let path = (logDir as NSString).appendingPathComponent(filename)
            guard let content = try? String(contentsOfFile: path, encoding: .utf8) else { continue }
            let lines = content.components(separatedBy: "\n")
                .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            let tail = lines.suffix(maxLines).joined(separator: "\n")
            if !tail.isEmpty {
                let device = filename
                    .replacingOccurrences(of: "test-", with: "")
                    .replacingOccurrences(of: ".log", with: "")
                sections.append("--- \(device) build log tail ---\n\(tail)")
            }
        }
        return sections.joined(separator: "\n\n")
    }

    // MARK: - get_capture_status

    static func handleGetCaptureStatus(_ params: CallTool.Parameters) async -> CallTool.Result {
        guard let taskId = params.arguments?["task_id"]?.stringValue else {
            return .init(content: [.text("Missing required parameter: task_id")], isError: true)
        }
        guard let state = await AsyncTaskStore.shared.state(taskId) else {
            return .init(content: [.text("No task found with id: \(taskId)")], isError: true)
        }
        switch state {
        case .running(let startedAt, let lastEventAt, let totalEventCount, let events, let logDir):
            let elapsed = Int(Date().timeIntervalSince(startedAt))
            let lastEventSec = Int(Date().timeIntervalSince(lastEventAt))
            let meaningful = events.filter { isMeaningfulEvent($0) }
            let recent = meaningful.suffix(20).joined(separator: "\n")
            let activityLine = totalEventCount > 0
                ? "(\(totalEventCount) lines processed, last activity \(lastEventSec)s ago)"
                : "(starting up)"

            // Collect all error events from the full event history (not just recent 20).
            // Device errors can be pushed off the suffix(20) window by a long parallel build.
            let allErrors = meaningful.filter { line in
                let t = line.trimmingCharacters(in: .whitespaces)
                return t.hasPrefix("✗") || deviceLogErrorPatterns.contains(where: { t.contains($0) })
            }

            // Scan log files for device failures - catches errors that xcodebuild writes to
            // stderr (appended by finalizeLog) which may not have appeared as events yet.
            var deviceFailureLines: [String] = allErrors
            if let logDir {
                let failures = scanDeviceLogs(logDir: logDir)
                for (device, error) in failures {
                    let line = "  ✗ Device \(device): \(error)"
                    if !deviceFailureLines.contains(line) {
                        deviceFailureLines.append(line)
                    }
                }
            }
            let failureSection = deviceFailureLines.isEmpty ? "" :
                "\n\nDevice failures detected:\n" + deviceFailureLines.joined(separator: "\n") +
                "\n\nIf a device has failed, ask the user whether to abort the run or wait for remaining devices."

            // When activity has gone silent (>60s), include the build log tail so Claude
            // can confirm the build ended and tests are executing, rather than seeing silence.
            let logTailSection: String
            if lastEventSec > 60, let logDir {
                let tail = tailDeviceLogs(logDir: logDir)
                logTailSection = tail.isEmpty ? "" : "\n\nBuild phase ended. Last lines from build log (tests are now executing):\n\(tail)"
            } else {
                logTailSection = ""
            }

            let inTestPhase = !logTailSection.isEmpty || recent.contains("✓")
            let pollAdvice = inTestPhase
                ? "Still running. Wait 5 seconds, then call get_capture_status(task_id: \"\(taskId)\") again."
                : "Still running. Wait 30 seconds, then call get_capture_status(task_id: \"\(taskId)\") again. Do not poll continuously."

            return .init(content: [.text("""
            status: running (\(elapsed)s elapsed)

            \(recent.isEmpty ? "" : recent + "\n\n")\(activityLine)\(logTailSection)\(failureSection)

            \(pollAdvice)
            """)], isError: !deviceFailureLines.isEmpty)
        case .completed(let captureId, let summary, let isError):
            return .init(content: [.text("""
            status: completed

            \(summary)

            Call get_capture_result(capture_id: "\(captureId)") for the full manifest.
            Call list_screenshots to browse captured images.
            """)], isError: isError)
        case .failed(let error, let events):
            let recent = events.suffix(10).joined(separator: "\n")
            // Surface preflight findings (⚑ lines) separately so the skill can act on them
            let findings = events.filter { $0.hasPrefix("⚑") }.joined(separator: "\n")
            let isDestinationError = error.hasPrefix("unsupported-destination:")
            let actionHint = isDestinationError
                ? """

                  To skip the unsupported device(s): remove them from storescreens.yml and re-run capture.
                  To add iPad/iPhone support: open Xcode → target → General → Supported Destinations.
                  """
                : "\n  Check the log files in the output directory for full xcodebuild output."
            return .init(content: [.text("""
            status: failed

            Error: \(error)
            \(findings.isEmpty ? "" : "\nPreflight findings:\n\(findings)\n")\(actionHint)

            Last events:
            \(recent)
            """)], isError: true)
        }
    }

    // MARK: - get_capture_result

    static func handleGetCaptureResult(_ params: CallTool.Parameters) async throws -> CallTool.Result {
        guard let id = params.arguments?["capture_id"]?.stringValue else {
            return .init(content: [.text("Missing required parameter: capture_id")], isError: true)
        }
        guard let entry = await ResultCache.shared.get(id: id) else {
            return .init(content: [.text("No capture result found for id '\(id)'. Results are kept for the 5 most recent captures per server session.")], isError: true)
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let manifestJSON = String(data: try encoder.encode(entry.manifest), encoding: .utf8) ?? "{}"

        let filteredEvents = entry.events.filter { isMeaningfulEvent($0) }
        let output = """
        captureId: \(id)
        Output: \(entry.outputDir.path)

        --- Events ---
        \(filteredEvents.joined(separator: "\n"))

        --- Manifest ---
        \(manifestJSON)
        """
        return .init(content: [.text(output)], isError: false)
    }

    // MARK: - check

    static func handleCheck(_ params: CallTool.Parameters) async throws -> CallTool.Result {
        let configPath = params.arguments?["config_path"]?.stringValue ?? "storescreens.yml"
        let directory = params.arguments?["directory"]?.stringValue ?? "."
        let captureConfig = try? ConfigLoader().load(from: configPath)

        let deviceContext: PreflightScanner.DeviceContext
        if let cfg = captureConfig {
            let hasIPad = cfg.devices.contains { $0.simulator.lowercased().contains("ipad") }
            let hasIPhone = cfg.devices.contains {
                !$0.simulator.lowercased().contains("ipad") && !$0.simulator.lowercased().contains("watch")
            }
            let hasMultipleLocales = (cfg.locales?.count ?? 0) > 1
            deviceContext = PreflightScanner.DeviceContext(hasIPad: hasIPad, hasIPhone: hasIPhone, hasMultipleLocales: hasMultipleLocales)
        } else {
            deviceContext = PreflightScanner.DeviceContext(hasIPad: true, hasIPhone: true)
        }

        let scanResult = PreflightScanner().scan(directory: directory, deviceContext: deviceContext)

        struct FindingOutput: Encodable {
            let severity: String
            let rule: String
            let file: String
            let line: Int
            let message: String
            let lineContent: String
        }
        var findings = scanResult.findings.map {
            FindingOutput(
                severity: $0.severity.rawValue, rule: $0.rule,
                file: $0.filePath, line: $0.lineNumber,
                message: $0.message, lineContent: $0.lineContent
            )
        }
        // Check for stale DerivedData
        if let cfg = captureConfig, let persistentPath = cfg.derivedDataPath {
            let expandedPath = (persistentPath as NSString).expandingTildeInPath
            if CaptureOrchestrator.isDerivedDataStale(
                derivedDataPath: expandedPath,
                testTarget: cfg.testTarget,
                project: cfg.project,
                workspace: cfg.workspace
            ) {
                let staleFinding = FindingOutput(
                    severity: "warning", rule: "stale-derived-data",
                    file: expandedPath, line: 0,
                    message: "Test source files are newer than the compiled test binary in DerivedData. " +
                        "xcodebuild may produce a stale test binary. To force a clean rebuild, run: rm -rf \"\(expandedPath)/Build/Products\"",
                    lineContent: ""
                )
                findings.append(staleFinding)
            }
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let json = String(data: try encoder.encode(findings), encoding: .utf8) ?? "[]"
        let summary = "\(scanResult.errors.count) error(s), \(scanResult.warnings.count + (findings.count - scanResult.findings.count)) warning(s)\n\n\(json)"
        return .init(content: [.text(summary)], isError: scanResult.hasErrors)
    }

    // MARK: - list_simulators

    static func handleListSimulators(_ params: CallTool.Parameters) async throws -> CallTool.Result {
        let manager = SimulatorManager()
        let devices = try await manager.listAvailableDevices()
        let includeWatch = params.arguments?["include_watch"]?.boolValue ?? false

        struct DeviceOutput: Encodable {
            let name: String
            let appStoreSize: String
            let udid: String
            /// Both display labels on a device with two (the iPhone Duo).
            let displays: [String]?
        }

        // Group by App Store size, with Watch devices explicitly requested.
        let profiles = (try? await manager.loadDeviceTypeProfiles()) ?? [:]
        var bySize: [String: [DeviceOutput]] = [:]
        for device in devices where device.isAvailable {
            guard let size = try? await manager.appStoreSize(for: device),
                  size.isIPhone || size.isIPad || (includeWatch && size.isAppleWatch) else { continue }
            let builtIn = profiles[device.deviceTypeIdentifier]?.builtInDisplays ?? []
            let displays = builtIn.count > 1 ? builtIn.map {
                AppStoreScreenSize(width: $0.width, height: $0.height, productFamily: size.productFamily).displayName
            } : nil
            let entry = DeviceOutput(name: device.name, appStoreSize: size.displayName, udid: device.udid, displays: displays)
            bySize[size.displayName, default: []].append(entry)
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let json = String(data: try encoder.encode(bySize), encoding: .utf8) ?? "{}"
        let count = bySize.values.reduce(0) { $0 + $1.count }
        return .init(content: [.text("\(count) available simulators grouped by App Store slot:\n\n\(json)")], isError: false)
    }

    // MARK: - list_screenshots

    static func handleListScreenshots(_ params: CallTool.Parameters) throws -> CallTool.Result {
        let outputDir = params.arguments?["output_dir"]?.stringValue ?? "storescreens-output"
        let manifestPath = (outputDir as NSString).appendingPathComponent("manifest.json")
        guard let data = FileManager.default.contents(atPath: manifestPath) else {
            return .init(content: [.text("No manifest.json at \(manifestPath). Run capture first.")], isError: true)
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let manifest = try decoder.decode(CaptureManifest.self, from: data)

        struct ScreenshotOutput: Encodable {
            let device: String
            let appStoreSlot: String
            let name: String
            let path: String
        }
        var screenshots: [ScreenshotOutput] = []
        for device in manifest.devices {
            for shot in device.screenshots {
                let fullPath = (outputDir as NSString).appendingPathComponent(shot.filename)
                screenshots.append(ScreenshotOutput(
                    device: device.simulatorName,
                    appStoreSlot: device.deviceType,
                    name: shot.name,
                    path: fullPath
                ))
            }
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let json = String(data: try encoder.encode(screenshots), encoding: .utf8) ?? "[]"
        return .init(content: [.text("\(screenshots.count) screenshot(s):\n\n\(json)")], isError: false)
    }

    // MARK: - get_screenshot

    static func handleGetScreenshot(_ params: CallTool.Parameters) throws -> CallTool.Result {
        guard let path = params.arguments?["path"]?.stringValue else {
            return .init(content: [.text("Missing required parameter: path")], isError: true)
        }
        guard let data = FileManager.default.contents(atPath: path) else {
            return .init(content: [.text("File not found: \(path)")], isError: true)
        }
        let base64 = data.base64EncodedString()
        return .init(content: [.image(data: base64, mimeType: "image/png", metadata: nil)], isError: false)
    }

    // MARK: - take_screenshot

    static func handleTakeScreenshot(_ params: CallTool.Parameters) async throws -> CallTool.Result {
        let manager = SimulatorManager()
        let device: SimulatorDevice

        if let udidValue = params.arguments?["udid"]?.stringValue {
            let allDevices = try await manager.listAvailableDevices()
            guard let found = allDevices.first(where: { $0.udid == udidValue }) else {
                return .init(content: [.text("Simulator with UDID '\(udidValue)' not found.")], isError: true)
            }
            device = found
        } else if let name = params.arguments?["simulator"]?.stringValue {
            device = try await manager.findDevice(named: name)
        } else {
            let allDevices = try await manager.listAvailableDevices()
            guard let booted = allDevices.first(where: { $0.isBooted }) else {
                return .init(content: [.text("No booted simulator found. Pass a simulator name or udid, or boot one first.")], isError: true)
            }
            device = booted
        }

        let shouldBoot = params.arguments?["boot"]?.boolValue ?? false

        if !device.isBooted {
            if shouldBoot {
                try await manager.boot(device.udid)
                // `boot` returns while the Apple logo is still up; wait for
                // the boot to finish, then give the home screen a moment to
                // draw.
                try await manager.waitUntilBooted(device.udid)
                try await Task.sleep(nanoseconds: 3_000_000_000)
            } else {
                return .init(content: [.text("Simulator '\(device.name)' is not booted. Pass boot: true to boot it automatically, or use list_simulators to find a booted simulator.")], isError: true)
            }
        }

        let tempPath = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + ".png").path
        try await manager.takeScreenshot(device.udid, outputPath: tempPath)

        guard let data = FileManager.default.contents(atPath: tempPath) else {
            return .init(content: [.text("Screenshot was taken but file could not be read.")], isError: true)
        }
        let base64 = data.base64EncodedString()
        try? FileManager.default.removeItem(atPath: tempPath)

        return .init(content: [.image(data: base64, mimeType: "image/png", metadata: nil)], isError: false)
    }

    // MARK: - read_config

    static func handleReadConfig(_ params: CallTool.Parameters) throws -> CallTool.Result {
        let configPath = params.arguments?["config_path"]?.stringValue ?? "storescreens.yml"
        let config = try ConfigLoader().load(from: configPath)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let json = String(data: try encoder.encode(config), encoding: .utf8) ?? "{}"
        return .init(content: [.text(json)], isError: false)
    }

    // MARK: - write_config

    static func handleWriteConfig(_ params: CallTool.Parameters) throws -> CallTool.Result {
        let configPath = params.arguments?["config_path"]?.stringValue ?? "storescreens.yml"
        let args = params.arguments ?? [:]

        // Load existing config to merge into, or build a minimal one
        var config: CaptureConfig
        if FileManager.default.fileExists(atPath: configPath) {
            config = try ConfigLoader().load(from: configPath)
        } else {
            // Minimal valid config - scheme and at least one device required to capture
            let scheme = args["scheme"]?.stringValue ?? "MyApp"
            config = CaptureConfig(scheme: scheme, devices: [], outputDir: "storescreens-output")
        }

        // Apply any provided fields
        if let v = args["scheme"]?.stringValue       { config.scheme = v }
        if let v = args["project"]?.stringValue      { config.project = v }
        if let v = args["workspace"]?.stringValue    { config.workspace = v }
        if let v = args["output_dir"]?.stringValue   { config.outputDir = v }
        if let v = args["test_target"]?.stringValue  { config.testTarget = v }
        if let v = args["test_class"]?.stringValue   { config.testClass = v }
        if let v = args["derived_data_path"]?.stringValue { config.derivedDataPath = (v as NSString).expandingTildeInPath }
        if let value = args["code_signing_allowed"]?.boolValue { config.codeSigningAllowed = value }

        if let value = args["result_bundle_dir"]?.stringValue { config.resultBundleDir = value }
        if let values = args["screenshots"]?.arrayValue { config.screenshots = values.compactMap { $0.stringValue } }
        if let values = args["launch_arguments"]?.arrayValue { config.launchArguments = values.compactMap { $0.stringValue } }
        if let values = args["screenshot_appearances"]?.objectValue { config.screenshotAppearances = values.compactMapValues { $0.stringValue } }

        if let devArray = args["devices"]?.arrayValue {
            // Pass every DeviceConfig field through. Rebuilding entries from
            // the name alone dropped platform ("macOS" targets turned back
            // into simulator lookups) and per-device tests.
            config.devices = devArray.compactMap { item -> DeviceConfig? in
                guard let object = item.objectValue,
                      let name = object["simulator"]?.stringValue else { return nil }
                return DeviceConfig(
                    simulator: name,
                    size: object["size"]?.stringValue,
                    platform: object["platform"]?.stringValue,
                    companion: object["companion"]?.stringValue,
                    companionScheme: object["companion_scheme"]?.stringValue,
                    tests: object["tests"]?.arrayValue?.compactMap { $0.stringValue },
                    display: object["display"]?.stringValue.flatMap { DeviceDisplay(rawValue: $0.lowercased()) }
                )
            }
            if let bad = devArray.compactMap({ $0.objectValue?["display"]?.stringValue })
                .first(where: { DeviceDisplay(rawValue: $0.lowercased()) == nil }) {
                throw CLIError.configInvalid(reason: "display must be outer or inner, not '\(bad)'")
            }
        }
        if let appArray = args["appearances"]?.arrayValue {
            config.appearances = appArray.compactMap { $0.stringValue }
        }
        if let locArray = args["locales"]?.arrayValue {
            config.locales = locArray.compactMap { $0.stringValue }
        }

        try ConfigLoader().write(config, to: configPath)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let json = String(data: try encoder.encode(config), encoding: .utf8) ?? "{}"
        return .init(content: [.text("Wrote \(configPath):\n\n\(json)")], isError: false)
    }
}

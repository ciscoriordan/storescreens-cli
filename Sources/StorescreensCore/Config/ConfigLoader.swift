import Foundation
import Yams

package struct ConfigLoader {
    package init() {}

    package func load(from path: String) throws -> CaptureConfig {
        let url = URL(fileURLWithPath: path)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw CLIError.configNotFound(path: path)
        }

        let contents = try String(contentsOf: url, encoding: .utf8)
        let decoder = YAMLDecoder()

        do {
            if let mapping = try Yams.load(yaml: contents) as? [String: Any] {
                let obsolete = ["render", "app_store_connect", "search_preview", "upload"].filter { mapping[$0] != nil }
                guard obsolete.isEmpty else {
                    throw CLIError.configInvalid(reason: "StoreScreens 4 only captures screenshots. Move \(obsolete.joined(separator: ", ")) to Koubou / ASC CLI configuration. Run 'storescreens migrate-config --config \(path)' to preserve the original configuration and write a capture-only file.")
                }
            }
            var config = try decoder.decode(CaptureConfig.self, from: contents)
            try Self.validate(config)
            // Normalize output_dir: strip leading "./" so relative paths like
            // "./storescreens-output" don't cause path resolution failures downstream.
            if config.outputDir.hasPrefix("./") {
                config.outputDir = String(config.outputDir.dropFirst(2))
            }
            return config
        } catch let error as DecodingError {
            throw CLIError.configInvalid(reason: Self.describe(error))
        } catch {
            throw CLIError.configInvalid(reason: error.localizedDescription)
        }
    }

    /// Where in the file a decoding error is and what is wrong, such as
    /// "devices.1.display: display must be outer or inner, not 'open'".
    /// Foundation's own description of a DecodingError names neither.
    package static func describe(_ error: DecodingError) -> String {
        let path: [CodingKey]
        let detail: String
        switch error {
        case .dataCorrupted(let context):
            (path, detail) = (context.codingPath, context.debugDescription)
        case .typeMismatch(_, let context), .valueNotFound(_, let context):
            (path, detail) = (context.codingPath, context.debugDescription)
        case .keyNotFound(let key, let context):
            (path, detail) = (context.codingPath + [key], context.debugDescription)
        @unknown default:
            return error.localizedDescription
        }
        let location = path.map { $0.intValue.map(String.init) ?? $0.stringValue }.joined(separator: ".")
        return location.isEmpty ? detail : "\(location): \(detail)"
    }

    package func write(_ config: CaptureConfig, to path: String) throws {
        try Self.validate(config)
        let encoder = YAMLEncoder()
        let yaml = try encoder.encode(config)
        try yaml.write(toFile: path, atomically: true, encoding: .utf8)
    }

    package static func validate(_ config: CaptureConfig) throws {
        for device in config.devices {
            if let scheme = device.companionScheme,
               device.companion == nil || scheme.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                throw CLIError.configInvalid(reason: "companion_scheme requires a companion simulator and a nonempty iOS scheme")
            }
            if let platform = device.platform, CapturePlatform(configValue: platform) == nil {
                throw CLIError.configInvalid(reason: "Unsupported platform '\(platform)'. Use iOS, watchOS, or macOS.")
            }
            if let companion = device.companion, companion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                throw CLIError.configInvalid(reason: "companion must name an iPhone simulator")
            }
            if device.companion != nil, let platform = device.platform,
               CapturePlatform(configValue: platform) != .watchOS {
                throw CLIError.configInvalid(reason: "companion is only supported for watchOS devices")
            }
            if device.display != nil, let platform = device.platform,
               CapturePlatform(configValue: platform) != .iOS {
                throw CLIError.configInvalid(reason: "display is only for iOS simulators with two built-in displays, such as the iPhone Duo")
            }
            // Capture keys its settings, screenshot directory and harness
            // entry by simulator name, so one simulator can show one display
            // per run.
            let displays = Set(config.devices.filter { $0.simulator == device.simulator }.map { $0.display?.rawValue ?? "" })
            if displays.count > 1 {
                let suggestion = device.simulator.hasSuffix(" Closed") ? "\(device.simulator) 2" : "\(device.simulator) Closed"
                throw CLIError.configInvalid(reason: "\(device.simulator) is listed more than once with different display values. "
                    + "One simulator captures one display per run: create a second one under another name, such as "
                    + "xcrun simctl create \"\(suggestion)\" com.apple.CoreSimulator.SimDeviceType.iPhone-Duo <runtime> "
                    + "with a runtime identifier from xcrun simctl list runtimes, and give each entry its own display.")
            }
        }
        guard !config.scheme.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw CLIError.configInvalid(reason: "scheme must not be empty")
        }
        guard !config.outputDir.isEmpty, config.keepRuns.map({ $0 >= 0 }) ?? true else {
            throw CLIError.configInvalid(reason: "output_dir must not be empty and keep_runs must be nonnegative")
        }
        let appearances = config.appearances ?? ["light", "dark"]
        guard !appearances.isEmpty, appearances.allSatisfy({ ["light", "dark"].contains($0) }) else {
            throw CLIError.configInvalid(reason: "appearances must contain light and/or dark")
        }
        if let overrides = config.screenshotAppearances, !overrides.isEmpty {
            guard let names = config.screenshots, !names.isEmpty,
                  overrides.keys.allSatisfy({ names.contains($0) }),
                  overrides.values.allSatisfy({ ["light", "dark"].contains($0) }) else {
                throw CLIError.configInvalid(reason: "screenshot_appearances requires an explicit screenshots list, matching names, and light/dark values")
            }
        }
    }
}

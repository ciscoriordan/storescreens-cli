import ArgumentParser
import Foundation
import StorescreensCore

struct LaurelsCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "laurels",
        abstract: "Prepare laurel layouts and render them with Koubou."
    )

    @Argument(help: "Laurel layout YAML file.")
    var config: String?

    @Option(name: .long, help: "Directory for the generated Koubou project.")
    var output: String?

    @Option(name: .long, help: "Override the canvas, for example 2064x2752.")
    var size: String?

    @Flag(name: .long, help: "Check clipping and collisions, then render with Koubou.")
    var render = false

    @Flag(name: .long, help: "Print a starter YAML file; Koubou is not needed for this option.")
    var printTemplate = false

    mutating func validate() throws {
        if printTemplate {
            guard config == nil, output == nil, size == nil, !render else {
                throw ValidationError("Use --print-template by itself, then edit the saved YAML file.")
            }
        } else {
            guard config != nil, output != nil else {
                throw ValidationError("Supply a layout YAML file and --output, or use --print-template to get started.")
            }
        }
    }

    func run() async throws {
        let resources = try Self.resourceDirectory()
        if printTemplate {
            print(try String(contentsOf: resources.appendingPathComponent("example.yml"), encoding: .utf8), terminator: "")
            return
        }
        let runtime = try Self.pythonForKoubou(path: ProcessInfo.processInfo.environment["PATH"] ?? "")
        let probe = try await ShellRunner().run(runtime, arguments: ["-c", #"""
        import importlib.metadata, re
        import koubou, yaml
        from playwright.sync_api import sync_playwright
        version = importlib.metadata.version('koubou')
        match = re.match(r'(\d+)\.(\d+)', version)
        if not match or tuple(map(int, match.groups())) < (0, 21):
            raise SystemExit('Koubou 0.21 or later is required')
        """#], timeout: .seconds(15))
        guard probe.succeeded else {
            throw ValidationError(Self.requirements)
        }
        guard let config, let output else {
            throw ValidationError("Supply a layout YAML file and --output.")
        }
        var arguments = [resources.appendingPathComponent("build.py").path, config, "--output", output]
        if let size { arguments += ["--size", size] }
        if render { arguments += ["--render"] }
        let result = try await ShellRunner().run(runtime, arguments: arguments, stdoutLineHandler: { print($0) })
        guard result.succeeded else { throw ExitCode(result.exitCode) }
    }

    static func resourceDirectory() throws -> URL {
        guard let directory = Bundle.module.url(forResource: "Laurels", withExtension: nil) else {
            throw ValidationError("The laurel layout pack is missing. Reinstall StoreScreens.")
        }
        return directory
    }

    static let requirements = """
    Koubou 0.21 or later is required for laurel layouts.
    Install with: brew install bitomule/tap/koubou
    Or use your Python installation: python3 -m pip install koubou
    Then prepare HTML rendering: kou setup-html
    Simulator setup and capture do not require Koubou.
    """

    static func executable(_ name: String, path: String) -> String? {
        for directory in path.split(separator: ":", omittingEmptySubsequences: false) {
            let candidate = URL(fileURLWithPath: directory.isEmpty ? "." : String(directory), isDirectory: true)
                .appendingPathComponent(name).path
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: candidate, isDirectory: &isDirectory),
               !isDirectory.boolValue, FileManager.default.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }

    static func pythonForKoubou(path: String) throws -> String {
        guard let kou = executable("kou", path: path) else {
            throw ValidationError(requirements)
        }
        // Homebrew and pip entry points name the Python environment that owns
        // Koubou. Reuse it so users do not need a second Python installation.
        if let file = FileHandle(forReadingAtPath: kou) {
            defer { try? file.close() }
            if let data = try? file.read(upToCount: 4096),
               let text = String(data: data, encoding: .utf8),
               let first = text.split(separator: "\n").first, first.hasPrefix("#!") {
                let words = first.dropFirst(2).split(whereSeparator: \.isWhitespace).map(String.init)
                if let interpreter = words.first {
                    if interpreter.hasPrefix("/"), URL(fileURLWithPath: interpreter).lastPathComponent.hasPrefix("python"),
                       FileManager.default.isExecutableFile(atPath: interpreter) {
                        return interpreter
                    }
                    if URL(fileURLWithPath: interpreter).lastPathComponent == "env",
                       let name = words.dropFirst().first, name.hasPrefix("python"),
                       let python = executable(name, path: path) {
                        return python
                    }
                }
            }
        }
        guard let python = executable("python3", path: path) else {
            throw ValidationError(requirements)
        }
        return python
    }
}

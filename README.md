![StoreScreens — XCUITest Screenshot Orchestration](assets/banner.png?v=interfaces)

# StoreScreens

**XCUITest Screenshot Orchestration**

StoreScreens sets up simulators, runs your XCUITest screenshot flows, and collects authentic raw captures across devices, locales, and appearances. It provides a Swift CLI and a capture-only MCP server.

It also includes `storescreens laurels`, which prepares configurable laurel badges and renders them through Koubou. The artwork and templates are bundled with the CLI.

## Why StoreScreens?

Taking a screenshot is easy. The valuable work is making the whole run repeatable: preparing the right app state, switching devices and languages, waiting for the UI to finish rendering, and checking the results.

StoreScreens provides one capture workflow across your apps, so each project does not need its own simulator setup and collection scripts. Your XCUITests define app state, navigation, and explicit waits. StoreScreens prepares simulators and paired devices, runs those tests, rejects failed or empty captures, and collects named PNGs with a manifest for review. Failed runs leave previous successful captures intact.

The division of work is simple:

- **StoreScreens:** prepare, capture, and validate test results.
- **[Koubou](https://github.com/bitomule/Koubou):** compose and render screenshots, including device frames, captions, and localization.
- **[ASC CLI](https://asccli.sh/):** upload screenshots and manage App Store Connect releases.

Koubou and ASC CLI are our recommendations, not required dependencies. Use the screenshot renderer and App Store Connect command-line tool you prefer. StoreScreens focuses on capture and does not manage their credentials.

## Install

Prebuilt binaries require an Apple silicon Mac with macOS 14 or later. Capture requires Xcode and the simulator runtimes your application needs.

### mise

```sh
mise use -g github:ciscoriordan/storescreens-cli@4.4.0
storescreens --version
```

### Homebrew

```sh
brew install ciscoriordan/tap/storescreens
```

### curl

```sh
curl -fsSL https://raw.githubusercontent.com/ciscoriordan/storescreens-cli/main/install.sh | sh
export PATH="$HOME/.local/bin:$PATH"
```

The curl installer downloads the latest release into `~/.local/bin`, including the MCP server and the resource bundle with the XCUITest template and laurel layout pack. Add that directory to your shell's PATH for future sessions, or set `INSTALL_DIR` when running the installer to choose another location.

### Build from source

```sh
swift build -c release
.build/release/storescreens --help
```

### Agent skill and MCP setup

From your application's project directory, install the [StoreScreens agent skill](https://github.com/ciscoriordan/storescreens-skill) with Node.js 22.20 or later:

```sh
npx skills add ciscoriordan/storescreens-skill
```

Choose your coding agent when prompted. Add `-g` to install across projects, then start a new agent session and ask it to set up screenshot capture for your app.

For MCP, add a local stdio server that launches `storescreens-mcp`. With the Codex CLI:

```sh
codex mcp add storescreens -- storescreens-mcp
```

For a mise-managed installation, use `mise exec -- storescreens-mcp` as the server command. Other clients can use [mcp.json.example](mcp.json.example). See the [Codex MCP setup guide](https://learn.chatgpt.com/docs/extend/mcp) for app settings.

### Koubou for screenshot rendering

[Koubou](https://github.com/bitomule/Koubou) adds layouts, device frames, captions, and localization to your raw captures. Koubou 0.21 or later is required for `storescreens laurels`. Simulator setup and capture work without it and support other renderers.

```sh
brew install bitomule/tap/koubou
kou --version
```

With a mise-managed Python, you can instead run `python3 -m pip install koubou`. Run `kou setup-html` to prepare HTML rendering, or `kou install-skills` to add Koubou's agent skills. See the [Koubou installation guide](https://github.com/bitomule/Koubou#-installation).

### ASC CLI for App Store Connect

[ASC CLI](https://asccli.sh/) manages App Store Connect and uploads your rendered screenshots. It is also optional and has its own credentials. StoreScreens capture makes no App Store Connect requests.

```sh
brew install asc
asc --version
```

You can also install it with `curl -fsSL https://asccli.sh/install | bash`. Register your App Store Connect API key with `asc auth login`; `asc auth login --help` lists the key ID, issuer ID, and private-key options. Run `asc install-skills` if you want its agent skills.

## Capture workflow

Run these commands from the application's project directory:

```sh
storescreens init
storescreens setup
# Add navigation and explicit waits to the generated ScreenshotTests.swift.
storescreens prepare
storescreens capture
kou generate koubou.yml
# Review the rendered screenshots, then upload them with ASC CLI.
```

`setup` generates an XCUITest harness that writes named PNGs directly to the capture cache and also saves XCTAttachments. You supply the navigation for each screen. The harness reads StoreScreens' locale, launch arguments, and screenshot filters. Existing validated application-specific harnesses can continue to be used.

A capture configuration:

```yaml
project: MyApp.xcodeproj
scheme: MyApp
output_dir: screenshots/raw
result_bundle_dir: screenshots/results

devices:
  - simulator: iPhone 18 Pro Max
  - simulator: iPad Pro 13-inch (M5)
    tests: [ScreenshotTests/testTabletScreens]

locales: [en-US, el]
appearances: [light, dark]
screenshots: [Home, Search, Detail]
test_target: MyAppUITests
test_class: ScreenshotTests
```

Use `storescreens list` to choose names installed on the machine. iPhone 17 Pro Max uses an iOS 26 runtime; iPhone 18 Pro Max uses iOS 27; the iPhone Duo needs iOS 27.1 or later (see [iPhone Duo](#iphone-duo)). Native macOS targets use `platform: macOS` with a name such as `Mac 2560x1600`.

The configuration also accepts `workspace` instead of `project`, `launch_arguments`, `derived_data_path`, `warmup_run`, `preflight`, `dismiss_system_alerts`, `status_bar`, `status_bar_arguments`, `keep_runs`, `keep_old_previews`, `locale_flags`, and `log_level`. `keep_runs: 1` merges successful captures into the output directory; zero keeps every run, and larger values keep that many timestamped runs.

Set `code_signing_allowed: true` when the app needs signed simulator entitlements for Keychain or app-group access. Capture uses the project's simulator signing settings in that case. The default remains `false`; no App Store Connect credentials are required.

Use `screenshot_appearances: {Home: dark}` to restrict an individual screenshot to an appearance. This requires an explicit `screenshots` list. Unrestricted screenshots run in the top-level appearances. The appearance stays in the output path and manifest, so downstream renderers receive the correct source image.

### Apple Watch

Watch-only apps and Watch apps with an iPhone companion use the same CLI and MCP capture workflow. Install a watchOS simulator runtime in Xcode and list Watch devices with `storescreens list --include-watch`. Select the Watch app's scheme when generating the configuration and harness:

```sh
storescreens init --scheme MyWatchApp
storescreens setup --scheme MyWatchApp
```

The scheme must include a watchOS UI Testing Bundle targeting the Watch app. Add navigation to the generated test, then run `storescreens prepare` and `storescreens capture`. A Watch configuration looks like this; use simulator names installed on your machine:

```yaml
project: MyApp.xcodeproj
scheme: MyWatchApp
devices:
  - simulator: Apple Watch Series 12 (46mm)
    platform: watchOS
    # For an app that requires an iPhone companion:
    # companion: iPhone 18 Pro
    # companion_scheme: MyPhoneApp
locales: [en-US, el]
appearances: [dark]
test_target: MyWatchAppUITests
test_class: ScreenshotTests
screenshots: [Home, Detail]
output_dir: screenshots/watch/raw
result_bundle_dir: screenshots/watch/results
```

`platform: watchOS` is inferred from the simulator when omitted. `companion` pairs and boots the specified iPhone with the Watch; an existing pairing with another phone is preserved and reported as an error. Set `companion_scheme` to the iPhone app's separate iOS scheme to build, install, and launch it before the Watch tests. Without that field, install and prepare the companion app separately. Keep the iPhone target out of the Watch scheme's test build action. Paired Watch devices run sequentially so activating a pair cannot interrupt another capture. Capture the phone and Watch with separate configurations and schemes.

Watch captures use dark appearance, including when `appearances` is omitted. Light-only selections are rejected. iOS appearance and status-bar overrides do not run on watchOS. Raw PNGs, Watch size labels, locale metadata, partial reruns, and retained `.xcresult` bundles work through both CLI and MCP. Rendering and uploads remain separate operations.

### iPhone Duo

StoreScreens 4.4 and later capture the iPhone Duo. It opens like a book. App Store Connect takes screenshots of both of its displays, each in either orientation: the outer display (1398x2034) shows the closed phone, and the inner display (2007x2853) shows it open. Both go in one iPhone Duo screenshot set of up to 10 images per localization. That set is separate from the required 6.9" or 6.5" iPhone set, and App Store Connect does not fill it by scaling other sizes. Apple requires it from April 2027 for apps built with the iOS 27.1 SDK or later. When an iPhone Duo simulator is installed, `storescreens init` adds it next to the main iPhone.

Choose the display for each device entry with `display`:

```yaml
devices:
  - simulator: iPhone 18 Pro Max
  - simulator: iPhone Duo
    display: inner
```

`display: inner` opens the simulator before the app launches, and `display: outer` keeps it closed. Without the key, the device stays closed unless your test opens it with `XCUIDevice.shared.hinge`. One simulator captures one display per run. To capture both, create a second iPhone Duo under another name and give each entry its own `display`:

```sh
xcrun simctl create "iPhone Duo Closed" com.apple.CoreSimulator.SimDeviceType.iPhone-Duo com.apple.CoreSimulator.SimRuntime.iOS-27-3
```

Each file is labeled by its size, as `iPhone Duo inner` or `iPhone Duo outer`, for example `en-US/light/iPhone_Duo_inner_Home.png`. Upload both displays to the same App Store Connect set; ASC CLI uses `--device-type IPHONE_DUO`.

Opening the simulator from a UI test needs Xcode 27.3 or later and an iOS 27.3 or later simulator runtime; older runtimes ignore the hinge, and capture refuses `display: inner` on them. XCTest's own images of the inner display are one pixel short in each direction (2006x2852) and keep the panel's orientation. On the iPhone Duo, the generated harness therefore asks StoreScreens to take each screenshot with `simctl` on the Mac, and its `.xcresult` attachments hold those same files. Capture rejects images that are black, that are not the requested display, or that are XCTest's own images of the inner display, and keeps the previous output. A harness from an earlier version saves XCTest's own images. `storescreens setup` does not replace an existing `ScreenshotTests.swift` without asking, and replacing it drops your navigation code, so print the current harness with `storescreens setup --print-template` and copy its iPhone Duo parts into yours: the `deviceSettings` and `deviceName` properties, the `harness.json` devices lookup and the `setDisplay()` call in `setUpWithError`, the `setDisplay`, `isHostCaptureServing` and `requestHostScreenshot` methods, and the whole `takeScreenshot` method. `--mode simple` cannot open the device and rejects `display: inner`. Capture rejects a config that lists the same simulator with two different displays.

## Commands

| Command | Purpose |
| --- | --- |
| `list` | List available simulators and their screen sizes |
| `init` | Generate capture configuration |
| `setup` | Generate an editable XCUITest screenshot harness |
| `prepare` | Boot simulators, set supported status bars, prepare companion apps, or install `--app MyApp.app` |
| `capture` | Run tests and collect raw screenshots |
| `collect` | Extract named attachments from an existing `.xcresult` |
| `check` | Check source for capture problems and device assumptions |
| `screenshot` | Capture a running simulator's current screen |
| `migrate-config` | Preserve a version 3 configuration and write capture settings |
| `laurels` | Prepare laurel layouts and optionally render them with Koubou |

Capture flags include `--locale`, `--appearance`, `--only`, `--no-parallel`, `--retries`, `--derived-data-path`, `--result-bundle-dir`, `--skip-check`, and `--verbose`. `--xcresult` collects XCTAttachments instead of filesystem PNGs. `--mode simple` captures an installed launch state after building the app; it does not navigate through screens. It uses Xcode's build settings to locate the actual app, including Release and custom product directories, without selecting a stale Debug build. `--keep-alive` applies to simple capture.

A persistent derived-data cache retains build products; simple capture still creates and cleans its own temporary screenshot workspace.

For Apple Watch, simple capture waits for simulator startup after every locale change, then runs an automatically generated XCUITest probe. The probe launches the built app with the requested locale and launch arguments, waits for it to reach the foreground with visible, labeled accessibility content, and captures the application itself. Startup errors, timeouts, app exits, and missing or blank images fail the run without replacing previous successful captures. No test target needs to be added to your project. Apps without accessible content, or screens that need specific data or navigation, should use a dedicated XCUITest capture flow with an explicit readiness assertion.

A narrowed run preserves manifest entries outside its locale or appearance scope. `--only Home,Search` replaces matching screenshots while keeping other names. Full runs replace the manifest. A failed test rejects the capture even if it saved screenshots; failed captures do not publish staged images over previous successful captures. Simultaneous capture processes are rejected because the test harness uses shared cache hints.

To collect results from a separate test run:

```sh
storescreens collect --result-bundle TestResults.xcresult \
  --simulator 'iPhone 18 Pro Max' --locale en-US --appearance light \
  --output screenshots/raw
```

Set `result_bundle_dir` to preserve original result bundles and test diagnostics in a unique directory per invocation. Without it, result bundles are temporary. Filesystem PNGs remain the primary capture path.

Attachment extraction uses a fresh temporary directory for each test result, including additional locales and retries, so an earlier export cannot block a later capture.

Capture disables Xcode's additional simulator diagnostics collection after failed tests. Failure messages and screenshot attachments remain in the `.xcresult`; the capture result does not wait for a full simulator diagnostics archive.

## Handoff to Koubou and ASC CLI

### Laurel layouts

`storescreens laurels` includes the laurel artwork from Flex's screenshots and works from a mise, Homebrew, or curl installation. Generate a starter file, edit its copy and optional image path, then render it:

```sh
storescreens laurels --print-template > laurels.yml
storescreens laurels laurels.yml --output screenshots/laurels --render
```

StoreScreens 4.3 adds `slender`, `wreath`, and `sprig` to the original `flex` style. White is the default. Use `color: gold` for muted gold on the branches and lettering, or `texture: gold` for a metallic finish on the branches. An explicit `style` overrides the slender branches selected by flat gold. Hex colors also work.

![Six laurel examples rendered with Koubou: Flex, Slender, Wreath, Sprig, muted Gold, and Gold foil](assets/laurel-styles.png)

Set `style`, `color`, and `texture` on each badge or under `defaults`. The layout adapts to phone, tablet, and landscape canvases and fits the text around each style's branch width.

```yaml
laurels:
  - title: 5,064 Verbs
    subtitle: [Spanish conjugations]
    nudge: {x_pct: -2, y_pct: 0}
    content_nudge: {x_pct: 0, y_pct: -3}
    inset_pct: 4
    branch_height: content
    color: gold
  - title: Every Tense
    branch_height: 180
    style: wreath
    texture: gold
```

In StoreScreens 4.2.1 and later, use `branch_height: content` to match the rendered title and subtitle, including line wraps. Set a number for pixels, or a quoted percentage such as `"6%"` to size the branches relative to the canvas height. Put `branch_height` under `defaults` to share it across badges.

`nudge` moves the badge, and `content_nudge` moves only its text. Values are percentages of the badge's width or height. Checked renders reject clipping and collisions before invoking Koubou and preserve previous PNGs when validation fails. Omit `--render` to prepare an editable Koubou project, or use `--size 2064x2752` to override the canvas. See the [complete layout settings](examples/laurels/README.md).

Koubou 0.21 or later is required for this workflow; run `kou setup-html` after installing it. `--print-template` works without Koubou. Capture and the MCP server remain independent of the rendering tools.

### Captures and uploads

Raw PNGs work with other screenshot renderers and upload tools too. Koubou and ASC CLI are our recommended combination, and the examples below use them.

`manifest.json` records the scheme, generator version, timestamp, simulator, screen-size label, locale, appearance, screenshot names, and relative PNG paths. For example, a capture can produce `en-US/light/iPhone_6.9_Home.png`. Reference those PNG paths as Koubou image assets; keep the rendering configuration, templates, fonts, reviewed copy, and capture configuration in the application's source control.

StoreScreens never uploads automatically. Render and review with Koubou, then use `asc screenshots upload` or ASC CLI's reviewed upload workflow. Keep existing approved device sizes, locale coverage, and copy during migration. A tooling change does not require replacing a queued App Store submission.

## Upgrading from version 3

Version 4 removes the built-in renderer, bezel library, templates, translations, search previews, Wall of Apps, binary upload, and all App Store Connect commands and MCP tools. Use separate rendering and App Store Connect tools; we recommend Koubou and ASC CLI. Existing credentials, including files under `~/.storescreens/`, are left in place.

Old `render`, `app_store_connect`, `search_preview`, and `upload` sections cause an actionable configuration error. To convert the capture settings:

```sh
storescreens migrate-config --config storescreens.yml
```

This saves an exact, private-permission `storescreens.yml.v3-backup` before writing the capture-only file. It transfers `render.slides.<name>.appearance` to `screenshot_appearances`, and preserves device selections, locales, launch arguments, test selectors, and screenshot ordering. It refuses to overwrite an existing backup. Port reviewed captions and layouts from that backup into Koubou; they are not automatically translated between rendering engines. Keep backups containing credentials out of source control.

## MCP

Configure `storescreens-mcp` as a stdio server; see [mcp.json.example](mcp.json.example). The server exposes only `capture`, `get_capture_status`, `get_capture_result`, `check`, `list_simulators`, `list_screenshots`, `get_screenshot`, `take_screenshot`, `read_config`, and `write_config`. Capture returns a task ID and streams progress through status polling. It uses the same capture implementation as the CLI.

The MCP `capture` tool accepts `locales`, `appearances`, `only`, `no_parallel`, and `retries`, as well as configuration and DerivedData paths. Use `list_simulators` with `include_watch: true` to discover Watch devices. Narrowed MCP runs preserve the other images and manifest entries just like the CLI. See the [complete capture and Koubou example](examples/README.md) for a standard-library MCP client, partial reruns, framing configurations, and an ASC CLI upload preview.

## Development

```sh
swift test
bash scripts/test-mcp.sh
# Koubou layout regression checks; requires Koubou and its HTML renderer.
python3 -m unittest discover -s examples/laurels -p 'test_*.py' -v
# Requires xcodegen and an iOS 27 runtime; creates and removes its own simulator.
python3 scripts/smoke-capture.py
# Requires xcodegen plus watchOS and iOS runtimes.
python3 scripts/smoke-watch-capture.py --sanity
python3 scripts/smoke-watch-capture.py
# Watch simple capture: also requires Pillow.
python3 scripts/smoke-watch-simple-capture.py --sanity
python3 scripts/smoke-watch-simple-capture.py
# iPhone Duo: requires Xcode 27.3, the iOS 27.3 or later runtime, xcodegen and Pillow.
python3 scripts/smoke-duo-capture.py --sanity
python3 scripts/smoke-duo-capture.py
# Type-checks the generated harness for iOS, watchOS and macOS (swift test runs it too).
bash scripts/typecheck-harness.sh
```

The simulator smoke test navigates a fixture app, captures two authentic screens, verifies partial reruns, then saves a screenshot and deliberately fails a test. It requires a nonzero capture exit and byte-identical previous output, verifies recovery, and collects the original images from a preserved `.xcresult`. It keeps its temporary artifacts for inspection.

The Watch smoke test generates watch-only and companion-app fixtures. It checks configuration and harness generation, CLI and MCP capture, pairing, Watch dimensions, attachment collection, partial reruns, and preservation of previous output after a failed test. `--sanity` runs one watch-only capture first. The script removes only its own simulators and retains its artifacts.

The Watch simple-capture smoke test exercises seven locales on both 42 mm and 46 mm Watch simulators, delayed visible content, app exits, and failure preservation. `--sanity` runs one size and locale first. It also checks Release builds and persistent DerivedData. The script creates and removes its own simulator pairs and retains its artifacts.

The iPhone Duo smoke test creates two iPhone Duo simulators, one with `display: inner` and one with `display: outer`, and captures a fixture app on both in parallel. It checks that every PNG is exactly one display at a size App Store Connect takes, is not black, and is labeled for that display, and that the `.xcresult` attachments are the same images. It then checks the failure paths: a harness that saves XCTest's own images is rejected without changing previous output, `display: inner` on an iOS 27.1 runtime is refused before building, and simple mode is refused. `--sanity` runs one inner-display capture of one screenshot. The script removes only its own simulators and retains its artifacts.

`python3 scripts/test-laurels-cli.py PATH_TO_RELEASE_ARCHIVE` extracts a release into an isolated directory and verifies bundled resources, a Koubou render, paths with spaces, missing-dependency instructions, and preservation of previous PNGs after a failed layout check. It also accepts the path to an installed `storescreens` executable.

Banner assets are generated from the original app icon in `assets/logo.png` and bundled OFL-licensed IBM Plex Sans fonts. Run `python3 scripts/generate-banner.py` after changing the tagline or artwork; it requires `fonttools[woff]`, `cairosvg`, and the Cairo library. The generator produces the README banner, an SVG source, and the social image.

## License

MIT.

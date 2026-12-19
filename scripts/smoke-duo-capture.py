#!/usr/bin/env python3
"""Validate iPhone Duo capture on real simulators.

Captures a generated app on two iPhone Duo simulators, one with
`display: inner` and one with `display: outer`, and checks that every PNG is
exactly the display App Store Connect takes (2007x2853 or 2853x2007 for the
inner display, 1398x2034 or 2034x1398 for the outer one), is not black, and is
labeled for that display. Then checks the failure paths: a harness that saves
XCTest's own images, `display: inner` on an iOS 27.1 runtime, and simple mode.

Run --sanity first: one inner-display capture of one screenshot.

Requires Xcode 27.3 or later, the iOS 27.3 or later simulator runtime, xcodegen
and Pillow. Artifacts are kept in a temporary directory; only the simulators
this script creates are removed.
"""
import argparse
import hashlib
import json
from pathlib import Path
import subprocess
import tempfile
import uuid

from PIL import Image

ROOT = Path(__file__).resolve().parents[1]
CLI = ROOT / ".build/debug/storescreens"
DUO_TYPE = "com.apple.CoreSimulator.SimDeviceType.iPhone-Duo"
INNER = {(2007, 2853), (2853, 2007)}
OUTER = {(1398, 2034), (2034, 1398)}

parser = argparse.ArgumentParser()
parser.add_argument("--sanity", action="store_true", help="One inner-display capture of one screenshot")
args = parser.parse_args()

ARTIFACTS = Path(tempfile.mkdtemp(prefix="storescreens-duo-"))
owned = []


def run(*command, **kwargs):
    print("Running:", " ".join(map(str, command)), flush=True)
    return subprocess.run(list(map(str, command)), check=True, **kwargs)


def runtimes():
    data = json.loads(run("xcrun", "simctl", "list", "runtimes", "--json", capture_output=True, text=True).stdout)
    found = {}
    for runtime in data["runtimes"]:
        if runtime["platform"] != "iOS" or not runtime["isAvailable"]:
            continue
        if any(t["identifier"] == DUO_TYPE for t in runtime.get("supportedDeviceTypes", [])):
            major, minor = (int(part) for part in runtime["version"].split(".")[:2])
            found[(major, minor)] = runtime["identifier"]
    return found


def create_duo(label, runtime):
    name = f"StoreScreensDuoSmoke-{label}-{uuid.uuid4().hex[:6]}"
    udid = run("xcrun", "simctl", "create", name, DUO_TYPE, runtime, capture_output=True, text=True).stdout.strip()
    owned.append(udid)
    return name


def check_png(path, sizes, what):
    with Image.open(path) as image:
        size = image.size
        lo, hi = image.convert("L").getextrema()
    assert size in sizes, f"{path.name} is {size[0]}x{size[1]}, not the {what} display"
    assert hi > 16, f"{path.name} is black"
    return size


def output_hashes(directory):
    return {str(path.relative_to(directory)): hashlib.sha256(path.read_bytes()).hexdigest()
            for path in directory.rglob("*") if path.is_file()}


available = runtimes()
hinge_runtimes = [version for version in available if version >= (27, 3)]
assert hinge_runtimes, "No iOS 27.3 or later runtime with the iPhone Duo is installed"
NEWEST = available[max(hinge_runtimes)]

run("swift", "build", cwd=ROOT)
(ARTIFACTS / "App").mkdir()
(ARTIFACTS / "UITests").mkdir()
(ARTIFACTS / "App/App.swift").write_text('''import SwiftUI
@main struct DuoSmokeApp: App {
    var body: some Scene {
        WindowGroup {
            NavigationStack {
                VStack(spacing: 24) {
                    Text("iPhone Duo smoke test").font(.largeTitle).accessibilityIdentifier("home")
                    NavigationLink("Open details") {
                        Text("A second app screen").font(.title).accessibilityIdentifier("detail")
                    }.accessibilityIdentifier("details")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.orange.opacity(0.35))
                .navigationTitle("StoreScreens")
            }
        }
    }
}
''')
template = (ROOT / "Sources/storescreens-cli/Resources/ScreenshotTests.swift.template").read_text()
FLOW = '''        XCTAssertTrue(app.staticTexts["home"].waitForExistence(timeout: 20))
        takeScreenshot(named: "Home")
        app.buttons["details"].tap()
        XCTAssertTrue(app.staticTexts["detail"].waitForExistence(timeout: 10))
        takeScreenshot(named: "Detail")
'''
test_source = ARTIFACTS / "UITests/ScreenshotTests.swift"
test_source.write_text(template.replace("{{SCREENSHOT_CALLS}}", FLOW))
(ARTIFACTS / "project.yml").write_text('''name: DuoSmoke
options:
  bundleIdPrefix: com.example.storescreens
  deploymentTarget:
    iOS: "27.0"
settings:
  base:
    GENERATE_INFOPLIST_FILE: YES
    CODE_SIGNING_ALLOWED: NO
    TARGETED_DEVICE_FAMILY: "1"
targets:
  DuoSmoke:
    type: application
    platform: iOS
    sources: [App]
  DuoSmokeUITests:
    type: bundle.ui-testing
    platform: iOS
    sources: [UITests]
    dependencies:
      - target: DuoSmoke
schemes:
  DuoSmoke:
    build:
      targets:
        DuoSmoke: all
    test:
      targets: [DuoSmokeUITests]
''')
run("xcodegen", "generate", "--spec", ARTIFACTS / "project.yml", "--project", ARTIFACTS)


def write_config(devices, screenshots):
    entries = "".join(f"  - simulator: {name}\n" + (f"    display: {display}\n" if display else "")
                      for name, display in devices)
    (ARTIFACTS / "storescreens.yml").write_text(f'''project: DuoSmoke.xcodeproj
scheme: DuoSmoke
devices:
{entries}locales: [en-US]
appearances: [light]
screenshots: [{", ".join(screenshots)}]
test_target: DuoSmokeUITests
test_class: ScreenshotTests
output_dir: captures
result_bundle_dir: results
derived_data_path: {ARTIFACTS}/DerivedData
preflight: false
''')


def shots(manifest_path):
    manifest = json.loads(manifest_path.read_text())
    return [(device["deviceType"], shot["name"], ARTIFACTS / "captures" / shot["filename"])
            for device in manifest["devices"] for shot in device["screenshots"]]


try:
    inner = create_duo("inner", NEWEST)
    if args.sanity:
        write_config([(inner, "inner")], ["Home"])
        run(CLI, "capture", "--no-parallel", "--retries", "0", "--only", "Home", cwd=ARTIFACTS)
        found = shots(ARTIFACTS / "captures/manifest.json")
        assert [(label, name) for label, name, _ in found] == [("iPhone Duo inner", "Home")], found
        size = check_png(found[0][2], INNER, "inner")
        print(f"Sanity passed: {found[0][2].name} is {size[0]}x{size[1]}. Artifacts: {ARTIFACTS}", flush=True)
        raise SystemExit(0)

    outer = create_duo("outer", NEWEST)
    write_config([(inner, "inner"), (outer, "outer")], ["Home", "Detail"])

    # 1. Both displays, captured in parallel: harness.json carries both
    #    devices' settings at once.
    run(CLI, "capture", "--retries", "0", cwd=ARTIFACTS)
    found = shots(ARTIFACTS / "captures/manifest.json")
    labels = sorted((label, name) for label, name, _ in found)
    assert labels == [("iPhone Duo inner", "Detail"), ("iPhone Duo inner", "Home"),
                      ("iPhone Duo outer", "Detail"), ("iPhone Duo outer", "Home")], labels
    for label, name, path in found:
        assert path.name.startswith(label.replace(" ", "_") + "_"), path.name
        size = check_png(path, INNER if label.endswith("inner") else OUTER, label.split()[-1])
        print(f"  {path.relative_to(ARTIFACTS)}: {size[0]}x{size[1]}", flush=True)

    # 2. The .xcresult keeps the same exact images as attachments.
    bundles = sorted((ARTIFACTS / "results").glob("*/*.xcresult"))
    assert bundles, "no result bundle"
    exported = ARTIFACTS / "attachments"
    for index, bundle in enumerate(bundles):
        run("xcrun", "xcresulttool", "export", "attachments", "--path", bundle, "--output-path", exported / str(index))
    attachment_sizes = set()
    for png in exported.rglob("*.png"):
        with Image.open(png) as image:
            attachment_sizes.add(image.size)
    assert attachment_sizes and attachment_sizes <= INNER | OUTER, attachment_sizes
    assert attachment_sizes & INNER and attachment_sizes & OUTER, attachment_sizes

    # 3. A harness that saves XCTest's own images (2006x2852, sideways) is
    #    rejected, and the previous output stays.
    before = output_hashes(ARTIFACTS / "captures")
    old_harness = template.replace('if deviceSettings["host_capture"] as? Bool == true, let deviceDir,',
                                   'if false, let deviceDir,')
    assert old_harness != template
    test_source.write_text(old_harness.replace("{{SCREENSHOT_CALLS}}", FLOW))
    write_config([(inner, "inner")], ["Home"])
    failed = subprocess.run([str(CLI), "capture", "--no-parallel", "--retries", "0", "--only", "Home"],
                            cwd=ARTIFACTS, capture_output=True, text=True)
    (ARTIFACTS / "xctest-images.log").write_text(failed.stdout + failed.stderr)
    assert failed.returncode != 0, "XCTest's own inner-display images were accepted"
    assert "do not show the display they should" in failed.stdout + failed.stderr, failed.stdout[-2000:]
    assert "2006x2852" in failed.stdout + failed.stderr or "2852x2006" in failed.stdout + failed.stderr
    assert output_hashes(ARTIFACTS / "captures") == before, "a rejected capture changed the previous output"
    test_source.write_text(template.replace("{{SCREENSHOT_CALLS}}", FLOW))

    # 4. display: inner on an iOS 27.1 runtime stops before building.
    old = [version for version in available if version < (27, 3)]
    if old:
        stale = create_duo("ios271", available[max(old)])
        write_config([(stale, "inner")], ["Home"])
        refused = subprocess.run([str(CLI), "capture", "--no-parallel", "--retries", "0"],
                                 cwd=ARTIFACTS, capture_output=True, text=True)
        assert refused.returncode != 0 and "Xcode 27.3" in refused.stdout + refused.stderr, refused.stdout[-2000:]
    else:
        print("No iOS runtime older than 27.3 with the iPhone Duo; skipped the old-runtime check", flush=True)

    # 5. Simple mode cannot open the device.
    write_config([(inner, "inner")], ["Home"])
    simple = subprocess.run([str(CLI), "capture", "--mode", "simple", "--no-parallel"],
                            cwd=ARTIFACTS, capture_output=True, text=True)
    assert simple.returncode != 0 and "needs UI-test capture" in simple.stdout + simple.stderr, simple.stdout[-2000:]
    assert output_hashes(ARTIFACTS / "captures") == before

    print(f"iPhone Duo capture passed. Artifacts: {ARTIFACTS}", flush=True)
finally:
    for udid in owned:
        subprocess.run(["xcrun", "simctl", "shutdown", udid], capture_output=True)
        subprocess.run(["xcrun", "simctl", "delete", udid], capture_output=True)

#!/usr/bin/env python3
"""Verify laurel resources and rendering from an isolated release or installed CLI."""
import argparse
import hashlib
import json
import math
import os
from pathlib import Path
import subprocess
import tarfile
import tempfile

from PIL import Image
import yaml


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("installation", type=Path, help="Release archive or installed storescreens executable")
    args = parser.parse_args()
    expected = (Path(__file__).resolve().parents[1] / "VERSION").read_text().strip()
    with tempfile.TemporaryDirectory(prefix="storescreens-laurels-cli-") as temporary:
        root = Path(temporary)
        source = args.installation.resolve()
        if source.name.endswith(".tar.gz"):
            installation = root / "installation"
            installation.mkdir()
            with tarfile.open(source) as archive:
                archive.extractall(installation, filter="data")
            binary = installation / "storescreens"
        else:
            binary = source
        project = root / "project with spaces"
        project.mkdir()

        def run(*arguments, environment=None, success=True):
            result = subprocess.run([str(binary), *arguments], cwd=project, env=environment,
                                    capture_output=True, text=True, timeout=120)
            if success != (result.returncode == 0):
                raise AssertionError(f"Unexpected exit {result.returncode}: {arguments}\n{result.stdout}\n{result.stderr}")
            return result

        assert run("--version").stdout.strip() == expected
        empty_path = {**os.environ, "PATH": str(root / "missing-tools")}
        template = run("laurels", "--print-template", environment=empty_path).stdout
        assert "laurels:" in template
        run("capture", "--help", environment=empty_path)
        config = project / "laurels.yml"
        config.write_text(template)
        missing = run("laurels", str(config), "--output", "generated", environment=empty_path, success=False)
        assert "Koubou 0.21 or later is required" in missing.stderr
        assert "brew install bitomule/tap/koubou" in missing.stderr
        settings = yaml.safe_load(template)
        settings["defaults"] = {"branch_height": "content"}
        settings["laurels"][0]["color"] = "gold"
        settings["laurels"][1]["branch_height"] = "6%"
        settings["laurels"][1]["style"] = "sprig"
        settings["laurels"][1]["texture"] = "gold"
        config.write_text(yaml.safe_dump(settings))
        run("laurels", str(config), "--output", "generated artwork", "--render")
        output = project / "generated artwork"
        report = json.loads((output / "layout-check.json").read_text())
        assert not report["errors"]
        first, second = report["badges"]
        for badge, expected_height, aspect in ((first, first["text"]["height"], 190 / 440),
                                                (second, 2868 * .06, 202 / 322)):
            assert all(math.isclose(branch["height"], expected_height, abs_tol=.1) for branch in badge["branches"])
            assert all(math.isclose(branch["width"], expected_height * aspect, abs_tol=.1) for branch in badge["branches"])
        image, = (output / "rendered").rglob("laurels.png")
        with Image.open(image) as pixels:
            assert pixels.size == (1320, 2868)
        digest = hashlib.sha256(image.read_bytes()).hexdigest()
        settings["laurels"][0]["nudge"] = {"x_pct": -100}
        config.write_text(yaml.safe_dump(settings))
        run("laurels", str(config), "--output", "generated artwork", "--render", success=False)
        assert json.loads((output / "layout-check.json").read_text())["errors"]
        assert hashlib.sha256(image.read_bytes()).hexdigest() == digest
        print(f"StoreScreens {expected}: bundled laurel render, paths with spaces, missing dependency, and failure preservation passed.")


if __name__ == "__main__":
    main()

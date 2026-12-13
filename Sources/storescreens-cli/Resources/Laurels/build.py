#!/usr/bin/env python3
"""Build a reusable laurel layout for Koubou from a small YAML configuration."""
import argparse
from html import escape
import json
from pathlib import Path
import re
import shutil
import subprocess

import yaml

ROOT = Path(__file__).resolve().parent
POSITIONS = ("above_title", "above_subtitle", "below_subtitle")
BRANCH_ARTWORK = {"flex": "laurel.svg", "slender": "laurel-slender.svg",
                  "wreath": "laurel-wreath.svg", "sprig": "laurel-sprig.svg"}
COLORS = {"white": "#fff", "gold": "#BB9F5F"}
BADGE_KEYS = {"title", "subtitle", "color", "position", "max_height_pct", "inset_pct",
              "nudge", "content_nudge", "title_scale", "subtitle_scale", "branch_scale", "branch_height", "style",
              "texture"}


def text(value, name):
    if isinstance(value, str):
        return value
    if isinstance(value, list) and all(isinstance(line, str) for line in value):
        return "\n".join(value)
    raise ValueError(f"{name} must be text or a list of text lines")


def number(value, name, lower, upper):
    if isinstance(value, bool) or not isinstance(value, (float, int)) or not lower <= value <= upper:
        raise ValueError(f"{name} must be a number from {lower} to {upper}")
    return value


def laurel_color(value, name):
    if isinstance(value, str):
        if value in COLORS:
            return COLORS[value]
        if re.fullmatch(r"#[0-9a-fA-F]{3}(?:[0-9a-fA-F]{3})?", value):
            return value
    raise ValueError(f"{name} must be white, gold, or a three- or six-digit hex color")


def branch_height(value, canvas_height, name):
    if value is None or value == "content":
        return value
    if isinstance(value, str) and re.fullmatch(r"(?:\d+(?:\.\d+)?|\.\d+)%", value):
        percent = number(float(value[:-1]), name, 0.1, 100)
        return canvas_height * percent / 100
    if type(value) in (int, float):
        return number(value, name, 1, 8192)
    raise ValueError(f'{name} must be "content", a pixel height, or a percentage like "6%"')


def load_config(path, size=None):
    data = yaml.safe_load(path.read_text())
    if not isinstance(data, dict):
        raise ValueError("The configuration must be a mapping")
    allowed = {"size", "title", "subtitle", "image", "background", "color", "font",
               "padding_pct", "gap_pct", "position", "max_columns", "defaults", "laurels"}
    unknown = data.keys() - allowed
    if unknown:
        raise ValueError(f"Unknown layout settings: {', '.join(sorted(unknown))}")
    data["size"] = size or data.get("size", [1320, 2868])
    if (not isinstance(data["size"], list) or len(data["size"]) != 2 or
            any(type(n) is not int or not 100 <= n <= 8192 for n in data["size"])):
        raise ValueError("size must contain two integer pixel dimensions from 100 to 8192")
    for key in ("title", "subtitle"):
        data[key] = text(data.get(key, ""), key)
    page_color = data.get("color", "white")
    data["color"] = laurel_color(page_color, "color")
    for key, default in (("background", "#182723"), ("font", "Georgia")):
        value = data.get(key, default)
        if not isinstance(value, str) or not value.strip() or any(c in value for c in ';{}<>\\'):
            raise ValueError(f"{key} must be a nonempty CSS color or font family without CSS declarations")
        data[key] = value
    data["padding_pct"] = number(data.get("padding_pct", 5), "padding_pct", 0, 20)
    data["gap_pct"] = number(data.get("gap_pct", 2), "gap_pct", 0, 10)
    data["max_columns"] = number(data.get("max_columns", 3), "max_columns", 1, 6)
    if type(data["max_columns"]) is not int:
        raise ValueError("max_columns must be an integer")
    data["position"] = data.get("position", "below_subtitle")
    if data["position"] not in POSITIONS:
        raise ValueError(f"position must be one of {', '.join(POSITIONS)}")
    defaults = data.get("defaults", {})
    if not isinstance(defaults, dict) or defaults.keys() - BADGE_KEYS:
        raise ValueError("defaults contains unknown badge settings")
    badges = data.get("laurels")
    if not isinstance(badges, list) or not 1 <= len(badges) <= 12:
        raise ValueError("laurels must contain between 1 and 12 badges")
    resolved = []
    for index, badge in enumerate(badges):
        if not isinstance(badge, dict) or badge.keys() - BADGE_KEYS:
            raise ValueError(f"laurels[{index}] contains unknown badge settings")
        overrides = badge
        badge = {**defaults, **overrides}
        for key in ("nudge", "content_nudge"):
            if isinstance(defaults.get(key, {}), dict) and isinstance(overrides.get(key, {}), dict):
                badge[key] = {**defaults.get(key, {}), **overrides.get(key, {})}
        for key in ("title", "subtitle"):
            badge[key] = text(badge.get(key, ""), f"laurels[{index}].{key}")
        if not (badge["title"].strip() or badge["subtitle"].strip()):
            raise ValueError(f"laurels[{index}] needs a title or subtitle")
        badge["position"] = badge.get("position", data["position"])
        if badge["position"] not in POSITIONS:
            raise ValueError(f"laurels[{index}].position is invalid")
        color = badge.get("color", page_color)
        badge["color"] = laurel_color(color, f"laurels[{index}].color")
        style = badge.get("style", "slender" if color == "gold" else "flex")
        if not isinstance(style, str) or style not in BRANCH_ARTWORK:
            raise ValueError(f"laurels[{index}].style must be one of {', '.join(BRANCH_ARTWORK)}")
        badge["style"] = style
        texture = badge.get("texture", "flat")
        if texture not in ("flat", "gold"):
            raise ValueError(f"laurels[{index}].texture must be flat or gold")
        badge["texture"] = texture
        for key, default, low, high in (("max_height_pct", 8, 2, 40), ("inset_pct", 4, -30, 30),
                                       ("title_scale", 1, .5, 2), ("subtitle_scale", 1, .5, 2),
                                       ("branch_scale", 1, .5, 2)):
            badge[key] = number(badge.get(key, default), key, low, high)
        badge["branch_height"] = branch_height(badge.get("branch_height"), data["size"][1],
                                               f"laurels[{index}].branch_height")
        for key in ("nudge", "content_nudge"):
            nudge = badge.get(key, {})
            if not isinstance(nudge, dict) or nudge.keys() - {"x_pct", "y_pct"}:
                raise ValueError(f"{key} accepts x_pct and y_pct")
            badge[key] = {axis: number(nudge.get(axis, 0), f"{key}.{axis}", -100, 100)
                          for axis in ("x_pct", "y_pct")}
        resolved.append(badge)
    data["laurels"] = resolved
    if "image" in data and data["image"] is not None:
        if not isinstance(data["image"], str) or not data["image"].strip():
            raise ValueError("image must be a file path")
        image = (path.resolve().parent / data["image"]).resolve()
        if not image.is_file():
            raise ValueError(f"Image does not exist: {image}")
        if image.suffix.lower() not in {".png", ".jpg", ".jpeg", ".webp"}:
            raise ValueError("image must be a PNG, JPEG, or WebP file")
        data["image"] = image
    return data


def build(config, output):
    """Generate HTML and a normal Koubou configuration; never modify the input."""
    output = output.resolve()
    if output.exists() and any(output.iterdir()) and not (output / ".laurel-project").is_file():
        raise ValueError("--output is not an existing generated laurel project; choose an empty directory")
    output.mkdir(parents=True, exist_ok=True)
    (output / ".laurel-project").write_text("Generated by the StoreScreens Koubou laurel example.\n")
    templates = output / "templates"
    templates.mkdir(exist_ok=True)
    for name in ("laurels.css", "laurels.js", "laurel.svg"):
        shutil.copyfile(ROOT / name, templates / name)
    image = config.get("image")
    image_html = ""
    if image:
        image_name = "content" + image.suffix.lower()
        shutil.copyfile(image, templates / image_name)
        image_html = f'<img class="main-image" data-kou-id="image" src="{escape(image_name)}" alt="">'
    values = {key: escape(config[key]) for key in ("title", "subtitle")}
    values["title"] = f'<h1 data-kou-id="title">{values["title"]}</h1>' if config["title"] else ""
    values["subtitle"] = f'<p class="subtitle" data-kou-id="subtitle">{values["subtitle"]}</p>' if config["subtitle"] else ""
    values["image"] = image_html
    styles = dict.fromkeys(badge["style"] for badge in config["laurels"])
    values["branch_templates"] = "\n  ".join(
        f'<template id="laurel-art-{style}">{(ROOT / BRANCH_ARTWORK[style]).read_text()}</template>'
        for style in styles
    )
    values["settings"] = json.dumps({k: v for k, v in config.items() if k != "image"}, ensure_ascii=False).replace("<", "\\u003c")
    html = (ROOT / "template.html").read_text()
    html = re.sub(r"@@(\w+)@@", lambda m: values[m[1]], html)
    (templates / "laurels.html").write_text(html)
    koubou = {"project": {"name": "Laurel layout", "device": "iPhone 16 Pro Max - Black Titanium - Portrait",
                           "output_size": config["size"], "output_dir": "rendered"},
              "screenshots": {"laurels": {"template": "templates/laurels.html", "frame": False}}}
    path = output / "koubou.yml"
    path.write_text(yaml.safe_dump(koubou, sort_keys=False))
    return path


def check_layout(template, size):
    from playwright.sync_api import sync_playwright
    with sync_playwright() as p:
        browser = p.chromium.launch()
        try:
            page = browser.new_page(viewport={"width": size[0], "height": size[1]}, device_scale_factor=1)
            page.goto(template.as_uri())
            report = page.evaluate("async () => await window.laurelLayoutReady")
            return report
        finally:
            browser.close()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("config", type=Path, nargs="?")
    parser.add_argument("--output", type=Path, help="Generated Koubou project directory")
    parser.add_argument("--print-template", action="store_true", help="Print a starter YAML file")
    parser.add_argument("--size", help="Override the canvas, for example 2064x2752")
    parser.add_argument("--render", action="store_true", help="Check geometry, then render with Koubou")
    args = parser.parse_args()
    try:
        if args.print_template:
            if args.config or args.output or args.size or args.render:
                raise ValueError("Use --print-template by itself")
            print((ROOT / "example.yml").read_text(), end="")
            return
        if args.config is None or args.output is None:
            raise ValueError("Supply a configuration file and --output, or use --print-template")
        size = None
        if args.size:
            if not re.fullmatch(r"\d+x\d+", args.size):
                raise ValueError("--size must have the form WIDTHxHEIGHT")
            size = list(map(int, args.size.split("x")))
        config = load_config(args.config, size)
        output = args.output.resolve()
        # Keep generated files separate from the source and from this layout pack.
        if args.config.resolve().is_relative_to(output) or ROOT.is_relative_to(output):
            raise ValueError("--output must be a separate generated directory")
        if config.get("image") and config["image"].is_relative_to(output):
            raise ValueError("The source image must be outside --output")
        path = build(config, output)
        print(f"Wrote {path}")
        if args.render:
            report = check_layout(output / "templates/laurels.html", config["size"])
            (output / "layout-check.json").write_text(json.dumps(report, indent=2) + "\n")
            if report["errors"]:
                raise ValueError("Layout needs adjustment: " + "; ".join(report["errors"]))
            subprocess.run(["kou", "generate", str(path)], check=True)
        else:
            print(f"Preview with: kou live {path}")
            print("Use --render to check clipping and collisions before rendering.")
    except (ValueError, OSError, yaml.YAMLError, subprocess.CalledProcessError) as error:
        parser.exit(1, f"error: {error}\n")


if __name__ == "__main__":
    main()

"""Regression checks for text fitting, visible artwork, offsets, and failure preservation."""
from copy import deepcopy
from io import BytesIO
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

from PIL import Image, ImageChops
from playwright.sync_api import sync_playwright
import yaml

from build import ROOT, build, load_config


class LaurelTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.playwright = sync_playwright().start()
        cls.browser = cls.playwright.chromium.launch()

    @classmethod
    def tearDownClass(cls):
        cls.browser.close()
        cls.playwright.stop()

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="storescreens-laurels-test-")
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.fixture = yaml.safe_load((ROOT / "example.yml").read_text())
        self.pages = []
        self.addCleanup(lambda: [page.close() for page in self.pages])

    def generate(self, settings=None):
        source = self.root / f"source-{len(self.pages)}.yml"
        source.write_text(yaml.safe_dump(settings or self.fixture))
        config = load_config(source)
        output = self.root / f"output-{len(self.pages)}"
        build(config, output)
        page = self.browser.new_page(viewport={"width": config["size"][0], "height": config["size"][1]})
        self.pages.append(page)
        page.goto((output / "templates/laurels.html").as_uri())
        report = page.evaluate("async () => await window.laurelLayoutReady")
        return page, report, source, output

    def test_default_phone_has_two_visible_laurels_in_one_row(self):
        page, report, _, _ = self.generate()
        self.assertEqual(report["errors"], [])
        self.assertEqual(report["rows"][0]["columns"], 2)
        visible = Image.open(BytesIO(page.screenshot())).convert("RGB")
        page.add_style_tag(content=".laurel-branch { visibility: hidden !important; }")
        hidden = Image.open(BytesIO(page.screenshot())).convert("RGB")
        # A CSS mask can have correct geometry and still render no leaves on file://.
        difference = ImageChops.difference(visible, hidden)
        changed_pixels = difference.convert("L").point(lambda value: 255 if value else 0).histogram()[255]
        self.assertGreater(changed_pixels, 5000)

    def test_phone_tablet_and_landscape_have_no_clipping_or_collisions(self):
        for size in ([1320, 2868], [2064, 2752], [3840, 1646]):
            with self.subTest(size=size):
                settings = deepcopy(self.fixture)
                settings["size"] = size
                settings["laurels"].append({"title": "Learn Offline", "subtitle": ["Practice anywhere"]})
                _, report, _, _ = self.generate(settings)
                self.assertEqual(report["errors"], [])
                self.assertEqual(len(report["badges"]), 3)

    def test_long_localized_copy_wraps_without_clipping(self):
        self.fixture["laurels"] = [{"title": "Conjugaciones españolas",
                                    "subtitle": ["Todos los tiempos y modos", "Práctica sin conexión"]}]
        _, report, _, _ = self.generate()
        self.assertEqual(report["errors"], [])

    def test_branches_match_text_after_wrapping(self):
        self.fixture["size"] = [420, 1000]
        self.fixture["laurels"] = [{
            "title": "A complete guide to Spanish verb conjugations",
            "subtitle": "Every tense",
            "branch_height": "content",
            "branch_scale": 1.5,
        }]
        page, report, _, _ = self.generate()
        self.assertEqual(report["errors"], [])
        title = page.locator('.laurel-title')
        self.assertGreater(title.bounding_box()["height"], title.evaluate(
            "element => parseFloat(getComputedStyle(element).lineHeight) + 1"))
        badge = report["badges"][0]
        for branch in badge["branches"]:
            self.assertAlmostEqual(branch["height"], badge["text"]["height"], delta=.1)
            self.assertAlmostEqual(branch["y"], badge["text"]["y"], delta=.1)

    def test_manual_branch_height_can_override_a_shared_height(self):
        self.fixture["defaults"] = {"branch_height": "4.5%", "branch_scale": 1.5}
        self.fixture["laurels"][1]["branch_height"] = 120
        for size in ([1320, 2868], [2064, 2752]):
            with self.subTest(size=size):
                self.fixture["size"] = size
                _, report, _, _ = self.generate()
                self.assertEqual(report["errors"], [])
                for badge, expected in zip(report["badges"], (size[1] * .045, 120), strict=True):
                    for branch in badge["branches"]:
                        self.assertAlmostEqual(branch["height"], expected, delta=.1)
                        self.assertAlmostEqual(branch["width"], expected * 450 / 802, delta=.1)

    def test_mixed_styles_use_their_own_artwork_and_fit_at_the_requested_height(self):
        self.fixture["defaults"] = {"style": "slender", "branch_height": "content"}
        self.fixture["laurels"] = [
            {"title": "Slender"},
            {"title": "Wreath", "style": "wreath", "branch_height": 180},
            {"title": "Sprig", "style": "sprig", "branch_height": "6%"},
            {"title": "Flex", "style": "flex", "branch_height": "content"},
        ]
        page, report, _, _ = self.generate()
        self.assertEqual(report["errors"], [])
        expected = [
            ("laurel-slender.svg", report["badges"][0]["text"]["height"], 190 / 440),
            ("laurel-wreath.svg", 180, 216 / 400),
            ("laurel-sprig.svg", 2868 * .06, 202 / 322),
            ("laurel.svg", report["badges"][3]["text"]["height"], 450 / 802),
        ]
        for badge, (asset, height, aspect) in zip(report["badges"], expected, strict=True):
            branches = page.locator(f'[data-kou-id="{badge["id"]}"] .laurel-branch svg')
            paths = branches.evaluate_all("nodes => nodes.map(node => node.querySelector('path').getAttribute('d'))")
            source = (ROOT / asset).read_text()
            self.assertEqual(len(paths), 2)
            self.assertEqual(paths[0], paths[1])
            self.assertIn(paths[0], source)
            for branch in badge["branches"]:
                self.assertAlmostEqual(branch["height"], height, delta=.1)
                self.assertAlmostEqual(branch["width"], height * aspect, delta=.1)

    def test_gold_texture_adds_grain_to_branches_while_leaving_lettering_solid(self):
        self.fixture.pop("color")
        self.fixture["defaults"] = {"style": "wreath", "texture": "gold"}
        self.fixture["laurels"] = [
            {"title": "Textured"},
            {"title": "Flat", "texture": "flat", "color": "gold"},
        ]
        page, report, _, _ = self.generate()
        self.assertEqual(report["errors"], [])
        textured = page.locator('[data-kou-id="laurel-1"]')
        flat = page.locator('[data-kou-id="laurel-2"]')
        path = lambda badge: badge.locator('svg path').first
        title = lambda badge: badge.locator('.laurel-title')
        css = lambda element, prop: element.evaluate("(node, prop) => getComputedStyle(node)[prop]", prop)
        self.assertEqual(css(title(textured), "color"), "rgb(255, 255, 255)")
        self.assertEqual(css(title(flat), "color"), "rgb(187, 159, 95)")
        self.assertEqual(css(path(flat), "fill"), "rgb(187, 159, 95)")
        branch = textured.locator('.laurel-branch').first
        with_grain = Image.open(BytesIO(branch.screenshot())).convert("RGB")
        page.add_style_tag(content=".laurel-branch svg { filter: none !important; }")
        without_grain = Image.open(BytesIO(branch.screenshot())).convert("RGB")
        self.assertIsNotNone(ImageChops.difference(with_grain, without_grain).getbbox())
        colors = with_grain.getcolors(with_grain.width * with_grain.height)
        self.assertTrue(any(red > green > blue for _, (red, green, blue) in colors))

    def test_gold_preset_selects_slender_unless_a_style_is_set(self):
        for inherited in ({"color": "gold"}, {"defaults": {"color": "gold"}}):
            with self.subTest(inherited=inherited):
                settings = {**self.fixture, **inherited, "laurels": [
                    {"title": "Inherited gold"},
                    {"title": "Gold wreath", "color": "gold", "style": "wreath"},
                    {"title": "Custom hex", "color": "#BB9F5F"},
                ]}
                page, report, _, _ = self.generate(settings)
                self.assertEqual(report["errors"], [])
                for badge, aspect in zip(report["badges"], (190 / 440, 216 / 400, 450 / 802), strict=True):
                    branch = badge["branches"][0]
                    self.assertAlmostEqual(branch["width"], branch["height"] * aspect, delta=.1)
                self.assertEqual(page.locator('.laurel-title').first.evaluate(
                    'node => getComputedStyle(node).color'), 'rgb(187, 159, 95)')

    def test_last_badge_is_centered_after_wrapping(self):
        self.fixture["laurels"].append({"title": "Learn Offline", "subtitle": ["Practice anywhere"]})
        page, report, _, _ = self.generate()
        self.assertEqual(report["errors"], [])
        self.assertEqual(report["rows"][0]["columns"], 2)
        last = page.locator('[data-kou-id="laurel-3"]').bounding_box()
        self.assertAlmostEqual(last["x"] + last["width"] / 2, 660, delta=1)

    def test_badges_reserve_space_for_a_content_image(self):
        source = self.root / "capture.png"
        Image.new("RGB", (390, 844), "#a86634").save(source)
        self.fixture["image"] = source.name
        page, report, _, _ = self.generate()
        self.assertEqual(report["errors"], [])
        self.assertGreater(page.locator('.main-image').bounding_box()["height"], 500)

    def test_each_position_is_in_document_order(self):
        self.fixture["laurels"] = [{"title": position, "position": position}
                                    for position in ("above_title", "above_subtitle", "below_subtitle")]
        page, report, _, _ = self.generate()
        self.assertEqual(report["errors"], [])
        top = lambda selector: page.locator(selector).bounding_box()["y"]
        self.assertLess(top('[data-kou-id="laurel-1"]'), top('h1'))
        self.assertLess(top('h1'), top('[data-kou-id="laurel-2"]'))
        self.assertLess(top('[data-kou-id="laurel-2"]'), top('.subtitle'))
        self.assertLess(top('.subtitle'), top('[data-kou-id="laurel-3"]'))

    def test_content_offsets_do_not_move_branches(self):
        first, _, _, _ = self.generate()
        before_leaf = first.locator('.laurel-branch').first.bounding_box()
        before_copy = first.locator('.laurel-copy').first.bounding_box()
        self.fixture["laurels"][0]["content_nudge"] = {"x_pct": 2, "y_pct": 3}
        second, report, _, _ = self.generate()
        self.assertEqual(report["errors"], [])
        self.assertEqual(before_leaf, second.locator('.laurel-branch').first.bounding_box())
        after = second.locator('.laurel-copy').first.bounding_box()
        self.assertAlmostEqual(after["x"] - before_copy["x"], report["badges"][0]["width"] * .02, delta=.1)
        self.assertAlmostEqual(after["y"] - before_copy["y"], report["badges"][0]["height"] * .03, delta=.1)

    def test_badge_offsets_move_artwork_and_copy_together(self):
        first, _, _, _ = self.generate()
        before = [first.locator(selector).first.bounding_box() for selector in ('.laurel-copy', '.laurel-branch')]
        self.fixture["laurels"][0]["nudge"] = {"y_pct": 5}
        second, report, _, _ = self.generate()
        self.assertEqual(report["errors"], [])
        for selector, box in zip(('.laurel-copy', '.laurel-branch'), before):
            after = second.locator(selector).first.bounding_box()
            self.assertAlmostEqual(after["y"] - box["y"], report["badges"][0]["height"] * .05, delta=.1)

    def test_excessive_manual_offsets_are_reported(self):
        self.fixture["laurels"][0]["nudge"] = {"x_pct": -100}
        _, report, _, _ = self.generate()
        self.assertTrue(any("outside the canvas" in error for error in report["errors"]))

    def test_excessive_content_offset_is_reported(self):
        self.fixture["laurels"][0]["content_nudge"] = {"y_pct": 100}
        _, report, _, _ = self.generate()
        self.assertTrue(any("text extends outside" in error for error in report["errors"]))

    def test_outward_branches_reserve_space_without_colliding(self):
        self.fixture["defaults"] = {"inset_pct": -30}
        self.fixture["laurels"] = [{"title": "A"}, {"title": "B"}]
        page, report, _, _ = self.generate()
        self.assertEqual(report["errors"], [])
        for badge in report["badges"]:
            for branch in badge["branches"]:
                self.assertGreaterEqual(branch["x"], badge["x"] - 1)
                self.assertLessEqual(branch["x"] + branch["width"], badge["x"] + badge["width"] + 1)

    def test_wide_layout_groups_badges_and_places_image_beside_copy(self):
        self.fixture["size"] = [3840, 1646]
        source = self.root / "capture.png"
        Image.new("RGB", (390, 844), "#a86634").save(source)
        self.fixture["image"] = source.name
        page, report, _, _ = self.generate()
        self.assertEqual(report["errors"], [])
        row = page.locator('.laurel-row[data-position="above_subtitle"]').bounding_box()
        image = page.locator('.main-image').bounding_box()
        self.assertLess(row["width"], 1500)
        self.assertLess(row["x"] + row["width"], image["x"])

    def test_branch_inset_keeps_text_centered(self):
        for font in ("Georgia", "serif", "Times New Roman"):
            with self.subTest(font=font):
                self.fixture["font"] = font
                self.fixture["laurels"][0]["inset_pct"] = 4
                page, _, _, _ = self.generate()
                before = page.locator('.laurel-copy').first.bounding_box()
                self.fixture["laurels"][0]["inset_pct"] = 15
                page, report, _, _ = self.generate()
                self.assertEqual(report["errors"], [])
                after = page.locator('.laurel-copy').first.bounding_box()
                self.assertAlmostEqual(before["x"] + before["width"] / 2, after["x"] + after["width"] / 2, delta=.5)

    def test_html_in_copy_is_text_and_cannot_break_out_of_settings(self):
        self.fixture["laurels"][0]["title"] = '</script><script>window.injected=true</script>'
        page, _, _, _ = self.generate()
        self.assertIsNone(page.evaluate('window.injected'))
        self.assertEqual(page.locator('.laurel-title').first.text_content(), self.fixture["laurels"][0]["title"])

    def test_invalid_keys_and_numbers_fail_before_generating(self):
        for patch in ({"laurels": [{"title": "Test", "nudeg": {}}]},
                      {"size": [0, 100]}, {"defaults": {"max_height_pct": float('nan')}},
                      {"defaults": {"branch_height": True}}, {"defaults": {"branch_height": "0%"}},
                      {"defaults": {"branch_height": -1}}, {"defaults": {"branch_height": "auto"}},
                      {"defaults": {"style": "unknown"}}, {"laurels": [{"title": "Test", "style": ["sprig"]}]},
                      {"defaults": {"texture": "unknown"}}, {"laurels": [{"title": "Test", "color": "unknown"}]},
                      {"max_columns": 1.5}, {"laurels": [{"title": ""}]}):
            with self.subTest(patch=patch):
                source = self.root / "invalid.yml"
                source.write_text(yaml.safe_dump({**self.fixture, **patch}))
                with self.assertRaises(ValueError):
                    load_config(source)

    def test_partial_nudges_inherit_defaults(self):
        self.fixture["defaults"] = {"nudge": {"x_pct": 1, "y_pct": 2}}
        self.fixture["laurels"][0]["nudge"] = {"y_pct": 3}
        source = self.root / "defaults.yml"
        source.write_text(yaml.safe_dump(self.fixture))
        self.assertEqual(load_config(source)["laurels"][0]["nudge"], {"x_pct": 1, "y_pct": 3})

    def test_failed_layout_preserves_previous_render(self):
        _, _, source, output = self.generate()
        rendered = output / "rendered/approved.png"
        rendered.parent.mkdir()
        rendered.write_bytes(b"previous successful render")
        settings = yaml.safe_load(source.read_text())
        settings["laurels"][0]["nudge"] = {"x_pct": -100}
        source.write_text(yaml.safe_dump(settings))
        result = subprocess.run([sys.executable, str(ROOT / "build.py"), str(source),
                                 "--output", str(output), "--render"], capture_output=True, text=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Layout needs adjustment", result.stderr)
        self.assertEqual(rendered.read_bytes(), b"previous successful render")

    def test_unrelated_output_directory_is_not_overwritten(self):
        (self.root / "important.html").write_text("keep this")
        config = load_config(ROOT / "example.yml")
        with self.assertRaisesRegex(ValueError, "choose an empty directory"):
            build(config, self.root)
        self.assertEqual((self.root / "important.html").read_text(), "keep this")


if __name__ == "__main__":
    unittest.main()

# Laurel layouts for Koubou

Reuse the laurel artwork from Flex's screenshots with a small YAML file.
StoreScreens 4.2 bundles the pack and exposes it through `storescreens laurels`.
Koubou renders the HTML; simulator setup, capture, and MCP work independently.
The artwork is covered by this repository's MIT license.

Install Koubou and prepare its HTML renderer:

```sh
python3 -m pip install koubou
kou setup-html
```

Generate a starter file from any StoreScreens installation, edit its text and
optional image path, and render a preview:

```sh
storescreens laurels --print-template > laurels.yml
storescreens laurels laurels.yml --output build/laurels-phone --render
storescreens laurels laurels.yml --size 2064x2752 --output build/laurels-tablet --render
```

The laurel workflow requires Koubou 0.21 or later and its HTML renderer. The CLI
uses Koubou's Python environment, including Homebrew's private environment, so
you do not need to install the same dependencies in a second Python. Missing
dependencies produce installation instructions. Printing the starter template
does not require Koubou. No source checkout, simulator, or App Store Connect
credentials are needed.

## Minimal configuration

```yaml
size: [1320, 2868]
title: Practice Spanish.
subtitle: A little practice, every day.
image: screenshots/home.png
laurels:
  - title: 5,064 Verbs
    subtitle: [Spanish conjugations]
  - title: Every Tense
    subtitle: [All moods and forms]
```

`image` is optional and resolves relative to the source YAML file. Supply an
authentic raw capture or an image already framed with Koubou; the helper does
not fabricate app screens or add device frames. It gives the image the space
remaining below the copy and badges, preserving its aspect ratio. On wide
canvases it places the image beside the copy and badges instead.

Titles and subtitles accept text or lists of explicit lines. Plain text wraps
when needed. Copy stays literal; HTML and Markdown are not interpreted.
Keep the YAML and approved claims in source control, and ignore generated output.

## Defaults and positioning

The layout measures the text, fits badges side by side when there is room,
wraps rows when needed, and centers the last partial row. Rows stay close to
their contents instead of spreading short badges across a wide canvas. Each text stack is
centered inside its branches. Long copy wraps and can shrink to 60% of its
starting size before the checked render rejects it. Nothing is truncated.

The default badge height is 8% of the canvas height. Global `defaults` apply to
every badge, and individual badges can override them:

```yaml
position: above_subtitle
max_columns: 3
defaults:
  max_height_pct: 8
  style: wreath
  branch_height: content
  color: white
  inset_pct: 4
laurels:
  - title: 5,064 Verbs
    subtitle: [Spanish conjugations]
    nudge: {x_pct: -2, y_pct: 0}
    content_nudge: {x_pct: 0, y_pct: -3}
    title_scale: 1.1
    subtitle_scale: 0.95
    texture: gold
  - title: Every Tense
    subtitle: [All moods and forms]
    branch_height: "6%"
    style: sprig
    color: gold
```

| Setting | Meaning |
| --- | --- |
| `position` | `above_title`, `above_subtitle`, or `below_subtitle` (default); can be set globally or per badge |
| `style` | `flex`, `slender`, `wreath`, or `sprig`. The default is `slender` with `color: gold` and `flex` otherwise |
| `max_height_pct` | Base badge height and text sizing as a percentage of the canvas height |
| `nudge.x_pct`, `nudge.y_pct` | Move the entire badge by a percentage of its own width or height |
| `content_nudge.x_pct`, `content_nudge.y_pct` | Move only the text, in the same badge-relative units |
| `inset_pct` | Move branches inward, as a percentage of badge height; negative values open them outward |
| `branch_height` | `content` matches the final title and subtitle stack, a number such as `180` sets pixels, and a quoted percentage such as `"6%"` uses the current canvas height |
| `branch_scale` | Scale the branches relative to the base badge height when `branch_height` is omitted or `null` |
| `title_scale`, `subtitle_scale` | Adjust the preferred text sizes independently |
| `color` | `white` (default), muted `gold` (`#BB9F5F`), or a three- or six-digit hex color for the branches and lettering |
| `texture` | `flat` (default) or `gold` for metallic shading and a fine grain on the branches |

Positive x moves right; positive y moves down. Global `padding_pct` defaults to
5% of the shorter canvas dimension. `gap_pct` defaults to 2% of canvas height.
`max_columns` limits row columns without forcing narrow text. `background`,
`color`, and `font` set the page palette and typeface; the default is Georgia.
Font files are not bundled.

StoreScreens 4.2.1 adds `branch_height` to set the height of both branches. The layout accounts for the
resulting width when it wraps and fits the text. `max_height_pct` still sets the
base height reserved for the badge and its preferred text size. A badge can use
`branch_height: null` to restore sizing from `max_height_pct` and `branch_scale`
when it inherits a height from `defaults`.

`flex` uses the original artwork. `slender` uses staggered, tapered leaves and
a curved stem. `wreath` uses a rounded branch with broad leaves, and `sprig` uses an open
silhouette of curved strokes. Styles can share a row and use the same `color`,
height, and spacing settings. The layout accounts for each style's natural width.

Use `texture: gold` with any style. The finish supplies the branch colors,
and `color` still sets the lettering. Use `texture: flat` on a badge to override
a texture inherited from `defaults`.

The title, subtitle, image, and each badge have `data-kou-id` annotations, so
Koubou writes their measured positions to `laurels.layout.json` beside the PNG.

## Preview and validation

To regenerate the README's comparison image from this repository's root, run
`storescreens laurels examples/laurels/styles.yml --output build/laurel-styles --render`.
Copy `laurels.png` from the generated `rendered/` directory to `assets/laurel-styles.png`
and to `public/laurel-styles.png` in the website repository.

Omit `--render` to generate an editable Koubou project without rendering:

```sh
storescreens laurels laurels.yml --output build/laurels-phone
kou live build/laurels-phone/koubou.yml
```

After changing the source YAML, rerun the helper with the same output directory.
Koubou's live preview picks up the regenerated HTML and styles. The canonical
layout sources are in `Sources/storescreens-cli/Resources/Laurels/`, which SwiftPM
copies into the installed resource bundle. Customize those sources and rebuild
StoreScreens to change the shared templates.

Use the helper's `--render` for final output. It checks the actual browser
geometry for text overflow, clipping, and collisions before invoking Koubou.
An invalid layout exits with an error and leaves previous rendered PNGs in
place. `layout-check.json` records the current result, including failed checks.
Direct `kou generate` does not run the helper's preflight; its HTML displays a
visible error panel when the positioning is invalid.

Run the regression checks without starting any simulators:

```sh
python3 -m unittest discover -s examples/laurels -p 'test_*.py' -v
```

For source-only development, `python3 examples/laurels/build.py` accepts the same
layout arguments and `--print-template`. It delegates to the bundled source
directory rather than maintaining a second copy of the layout implementation.

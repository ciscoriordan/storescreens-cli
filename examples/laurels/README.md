# Laurel layouts for Koubou

Reuse the laurel artwork from Flex's screenshots with a small YAML file. Koubou
renders the HTML; StoreScreens' CLI and MCP server continue to handle capture.
The artwork is covered by this repository's MIT license.

Install Koubou and prepare its HTML renderer:

```sh
python3 -m pip install koubou
kou setup-html
```

From this repository, copy `examples/laurels/example.yml` into your app's
marketing directory and edit its text. Generate and render a preview:

```sh
python3 examples/laurels/build.py ../MyApp/marketing/laurels.yml \
  --output ../MyApp/build/laurels-phone --render
python3 examples/laurels/build.py ../MyApp/marketing/laurels.yml \
  --size 2064x2752 --output ../MyApp/build/laurels-tablet --render
```

The helper requires Python with Koubou's dependencies, including PyYAML and
Playwright. It was validated with Koubou 0.21.0. Use your mise-managed Python
when available. No simulator or App Store Connect credentials are needed.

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
  color: "#f4ead5"
  inset_pct: 4
laurels:
  - title: 5,064 Verbs
    subtitle: [Spanish conjugations]
    nudge: {x_pct: -2, y_pct: 0}
    content_nudge: {x_pct: 0, y_pct: -3}
    branch_scale: 1.05
    title_scale: 1.1
    subtitle_scale: 0.95
  - title: Every Tense
    subtitle: [All moods and forms]
```

| Setting | Meaning |
| --- | --- |
| `position` | `above_title`, `above_subtitle`, or `below_subtitle` (default); can be set globally or per badge |
| `max_height_pct` | Badge height as a percentage of the canvas height |
| `nudge.x_pct`, `nudge.y_pct` | Move the entire badge by a percentage of its own width or height |
| `content_nudge.x_pct`, `content_nudge.y_pct` | Move only the text, in the same badge-relative units |
| `inset_pct` | Move branches inward, as a percentage of badge height; negative values open them outward |
| `branch_scale` | Scale both branches without scaling the text |
| `title_scale`, `subtitle_scale` | Adjust the preferred text sizes independently |
| `color` | Three- or six-digit hex color for the badge and text |

Positive x moves right; positive y moves down. Global `padding_pct` defaults to
5% of the shorter canvas dimension. `gap_pct` defaults to 2% of canvas height.
`max_columns` limits row columns without forcing narrow text. `background`,
`color`, and `font` set the page palette and typeface; the default is Georgia.
Font files are not bundled.

The title, subtitle, image, and each badge have `data-kou-id` annotations, so
Koubou writes their measured positions to `laurels.layout.json` beside the PNG.

## Preview and validation

Omit `--render` to generate an editable Koubou project without rendering:

```sh
python3 examples/laurels/build.py ../MyApp/marketing/laurels.yml \
  --output ../MyApp/build/laurels-phone
kou live ../MyApp/build/laurels-phone/koubou.yml
```

After changing the source YAML, rerun the helper with the same output directory.
Koubou's live preview picks up the regenerated HTML and styles. You can also
customize the template in this layout pack and regenerate the project.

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

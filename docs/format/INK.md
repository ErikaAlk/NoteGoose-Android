# NoteGoose ink model and offline SVG export

You can extract a **transparent ink overlay** for each page of a working document or a single-notebook exchange file. The converter uses the outline saved with each stroke. You can run it without installing NoteGoose, Swift, fonts or a brush engine. Saved outlines preserve the effects of pressure, stroke taper, pencil grain, erasing and text selection as the app rendered them.

## Run the converter and check the output

Run the commands from the root of the file format package. They use only the Python 3.9 or later standard library. Keep [notegoose_extract.py](../../Tools/notegoose_extract.py) and [notegoose_to_svg.py](../../Tools/notegoose_to_svg.py) in the same directory. Use a copy of the input that no process is modifying. The parent directory for each output must exist and be writable. Choose two new, unused directory names for the outputs. The Swift paths in this guide let you check the implementation. Conversion works without the app source code.

```sh
python3 -B Tools/notegoose_extract.py Examples/Sample.notegoose Sample-extracted
python3 -B Tools/notegoose_to_svg.py Sample-extracted Sample-ink
```

You can also use `Examples/Sample.ngexport` as the input in the first step. See [BACKUP.md](BACKUP.md) for library backups. The SVG converter accepts only the output of extracting a single notebook. It reads the original binary records, including `manifest.plist` and `pages/000001.plist`, and ignores the human-readable JSON and media files. Editing the JSON has no effect on the SVG. To generate content from edited JSON, repack it with the `--from-json` option of [notegoose_pack.py](../../Tools/notegoose_pack.py), then extract the new document. The bundled `Examples/Hello` contains only a rectangle, so its ink overlay is empty.

The converter numbers pages from 1 in `document.pages` order and uses six decimal digits for the filenames. Page 1 is `000001.svg`. Pages without ink still produce transparent SVGs at the corresponding page size. The root element’s `data-page-id` holds the original page UUID. Each path’s `id` consists of `ink-` followed by the original stroke UUID. The terminal reports page and stroke counts and the numbers of images, shapes and text boxes omitted.

**Scope.** The converter omits the PDF, its embedded annotations, paper backgrounds, images, shapes and text boxes. It also omits audio, links, recording timestamps, selected text and undo history. Ink that other object types covered may become visible on the transparent overlay. Viewport clipping limits what you see. The SVG source can still contain coordinates outside the crop. Never use the output for redaction or as a full backup.

## Pages and coordinates

Each page record is a `CommittedPage` (`Packages/DocumentCore/Model.swift`). Its `page` must match the page descriptor at the same position in the manifest. Filter `entries` to records with `kind=page`. Their `key` values must match the sequence of page UUIDs. Other records can appear between page entries. Verify each page’s byte count and SHA-256 against the original binary bytes. Reserializing a plist or using JSON invalidates this check.

Use `page.mapping` for the current page. Measurements are in points, with 1 pt equal to 1/72 inch. The origin is at the upper left of the current page. The x-axis points right and the y-axis points down. The SVG uses `width="Wpt"`, `height="Hpt"`, `viewBox="0 0 W H"` and `overflow="hidden"`. Let w and h be the width and height of `crop`. Subtract `crop.x` and `crop.y` from the source PDF coordinates to obtain x and y, then apply the transformation for the page rotation.

| mapping.rotation in degrees | W × H | PDF point mapped to current page coordinates |
| --- | --- | --- |
| 0 | w × h | (x, h − y) |
| 90 | h × w | (y, x) |
| 180 | w × h | (w − x, y) |
| 270 | h × w | (h − y, w − x) |

Use the last column only to align PDF content with the page. **Ink is already positioned in page coordinates.** Apply only the per-stroke matrix below. Do not subtract the crop origin, apply page rotation or flip the y-axis again. `originalMapping` holds the mapping of the original physical page. `retainedCrop` records the area retained by cropping. Neither field replaces the current viewport.

## Stroke records and frozen geometry

Each item in `strokes` is a `Stroke` dictionary. A point is a dictionary with numeric `x` and `y` fields. A rectangle also has `width` and `height`. Optional fields generally omit the key when the value is absent.

| Field | Contents and use |
| --- | --- |
| `id` | Stroke UUID. Fragments and copies each have their own identifiers. |
| `raw` | Array of actual input samples. Each has a `point` and a nonnegative, nondecreasing `seconds` value. Optional fields include `pressure` (0 to 1), `altitude`, `azimuth` and the UIKit estimation fields `estimatedMask`, `awaitingMask` and `updateIndex`. |
| `center` | Array of modeled centerline points. The app may have smoothed the points or straightened the stroke between its endpoints. Single points and fragments require special handling beyond ordinary polylines. |
| `outline` | Ordered points of the first closed contour. |
| `additionalContours` | Optional array of further contours, including holes left by erasing, pencil grain and disconnected regions. Preserve their order and winding direction. |
| `brush`, `inkColor` | Brush dictionary and optional preset or custom color. See the tables below. |
| `rotation`, `uniformScale`, `translation` | Placement angle, uniform scale and translation for this stroke. The defaults are 0, 1 and (0, 0), respectively. |
| `fragmentOf` | Optional original stroke ID. The original may have been deleted. Render the current fragment directly. |
| `highlightedText`, `highlightGlyphs` | Optional selected text and glyph bounds. Each glyph entry has a UTF-16 position `offset`, a line number `line` and a rectangle `box`. The outline already contains the highlight geometry. |
| `link` | Optional navigation information for the object. The SVG neither follows the link nor embeds the target. |

`PencilSurface` (`Packages/EditorKit/PencilSurface.swift`) collects coalesced touches. Predicted points update the preview only. `LiveInk.freeze` (`Packages/InkEngine/LiveInk.swift`) attaches actual samples to the currently visible geometry. Late updates to estimated values, stationary presses and partial erasures can break the one-to-one correspondence between raw samples and outlines. To reproduce the saved appearance, follow `frozenPath` (`Packages/InkGeometry/PartialEraser.swift`). Do not reconstruct stroke width from `raw` or `center`. Each contour needs at least three points. Start with `M`, connect subsequent points using `L` and close with `Z`. Put all contours of a stroke in **one path** and fill it once with `fill-rule="nonzero"`. Filling contours separately or using the even-odd rule changes the appearance of overlaps and holes.

Stroke angles are measured in radians, with positive values rotating clockwise. Let θ be `rotation`, s be `uniformScale` (s > 0) and (tx, ty) be the translation. Following `ObjectRotation` (`Packages/DocumentCore/ObjectRotation.swift`), set any sine or cosine with an absolute value below 1e−14 to zero, then compute a = s cos θ and b = s sin θ.

```text
x' = a x − b y + tx
y' = b x + a y + ty
SVG transform = matrix(a b -b a tx ty)
```

When scaling or rotating around an arbitrary center, the app already accounts for that center in the translation. For example, θ = π/2, scale 2 and translation (31, 22) give `matrix(0 2 -2 0 31 22)`. Local point (1, 2) maps to page point (27, 24).

## Brushes, colors and compositing

The string suffix of `brush.kind` and the integer `brush.version` are independent of each other and of the enclosing manifest version. The rules below follow `Brush.isValid` and `Brush.opacity` (`Packages/DocumentCore/Model.swift`) and `Ink.swift` (`Packages/InkEngine/Ink.swift`).

| kind | version | Rendering |
| --- | --- | --- |
| Omitted | 1, 2 | Fully opaque pen. Version 2 uses a swept nib. |
| `ballpoint.v1` | 1 | Fully opaque ballpoint pen. |
| `fountain.v1` | 1 to 7 | Fully opaque fountain pen. Frozen contours preserve differences between the modeling algorithms of each version. |
| `brushPen.v1` | 1 | Fully opaque brush pen. |
| `pencil.v1` | 1 | Pencil with translucent layering and fill opacity 0.76. |
| `highlighter.v1` | 1, 2 | Highlighter with opacity 0.36 and multiply blending. Version 2 requires `markerAutoStraight=true`. |

Only the highlighter accepts `markerAutoStraight`. Version 1 may omit it. The other required settings are `width` (0.1 to 40), `aspect` (0.1 to 1), `pressureCurve` (0.1 to 4), `angle` (finite) and `smoothing`, `velocity`, `corner` and `taper` (each 0 to 1). All ranges include both endpoints. The brush angle plays no part in the stroke placement matrix.

| inkColor | Source color | SVG fill |
| --- | --- | --- |
| Omitted or `graphite.v1` | DeviceGray 0.1 | `rgb(10%,10%,10%)`, an sRGB approximation |
| `red.v1` | sRGB (214, 34, 54) / 255 | `#d62236` |
| `blue.v1` | sRGB (42, 76, 188) / 255 | `#2a4cbc` |
| `green.v1` | sRGB (18, 124, 70) / 255 | `#127c46` |
| `yellow.v1` | sRGB (1, 0.84, 0) | `rgb(100%,84%,0%)` |
| `#RRGGBB` | sRGB with 8 bits per channel | Six uppercase hexadecimal digits prefixed with a hash, such as `#07EFA0` |

Preset names are case-sensitive. A custom color must start with `#` followed by exactly six ASCII hexadecimal digits. Each pair gives one channel in red, green, blue order. The inputs `#07eFa0` and `#07EFA0` represent the same color. Colors carry no alpha channel. The converter still writes `fill-opacity="0.36"` for highlighters and `fill-opacity="0.76"` for pencils. Shorthand, eight-digit values, leading or trailing whitespace and invalid characters all cause conversion to fail.

A custom color in any of `strokes[].inkColor`, `shapes[].color` or `textBoxes[].inkColor` requires notebook manifest v13. The SVG tool validates these fields for shapes and text boxes as well, even though it draws only the ink. With preset colors alone, the manifest version depends on the other features in use. A standalone `InkRecording` uses its own `formatVersion`, which is 12 when any stroke has a custom color. Neither this value nor `brush.version` can serve as the notebook manifest version.

`PDFEngine.fillInk` (`Packages/PDFEngine/PDFSource.swift`) uses multiply blending for highlights. The tool writes `mix-blend-mode:multiply` on each highlight path. The viewer must support CSS blend modes and composite the underlying objects in the same context. Placing the transparent SVG over a PDF as an isolated image generally prevents each stroke from blending with the PDF. The background, omitted objects, color management and antialiasing all affect the final pixels.

## Layers and visibility

Build the object sequence from bottom to top according to `PageContent.objects` (`Packages/DocumentCore/PageLayers.swift`). Then draw each item in turn as `PageObjectDrawing` (`Packages/PDFEngine/PageObjectDrawing.swift`) does.

1. The default order is `images`, `shapes`, `strokes`, `textBoxes`. Preserve array order within each group. The reference key is `(kind, id)` with kinds `image`, `shape`, `ink` and `text`, respectively.
2. Take existing objects in the order of their references in `layerOrder`. Deleted objects can leave empty slots for undo. Skip any references to missing objects. Append the remaining objects in default order.
3. Number the full sequence from zero. Each stroke’s `data-layer-index` stores that index. An ink-only export can have gaps in its indices.
4. `lockedRefs` identifies locked objects, which remain visible. SVG records the lock in `data-locked` without enforcing it in editors. The current format has no persistent switch for hiding layers. The converter rejects unknown visibility fields and layer types because it cannot determine how to display them.

## Error handling and verification

The script supports manifest versions v1 through v13. It uses the extractor’s binary plist and path checks, with a 16 MiB limit for the manifest and a 128 MiB limit per page. It reads one page at a time and needs additional memory for the current page’s decoded objects. It validates page order, UUIDs, digests, dimensions, layer references, brushes and contours. It rejects nonfinite numbers, overflow and unsupported stroke fields. Object rotation requires at least manifest v2, locks require v3, links require v5 and custom colors require v13. The app still needs to validate media decoding, text layout, link semantics and the full library. SHA-256 detects discrepancies between a page and the manifest. It cannot authenticate the source of the manifest.

Only the page number determines the output filename. The SVG contains no titles, selected text, URLs or file paths. The destination must be new and outside the input directory. The script rejects symbolic links for the input directory, the pages directory and the files it reads. It renames the staged output into place under the destination’s parent only after all pages succeed. On ordinary errors it exits with a nonzero status and cleans up temporary results. Run it in a directory with no concurrent writers. A forced shutdown or power failure can leave a temporary directory behind.

Run the example at the start of this guide to generate `Sample-ink`. Then extract the ink from the exchange file for the same notebook and compare the SVGs from the two storage formats.

```sh
python3 -B Tools/notegoose_extract.py Examples/Sample.ngexport Exchange-extracted
python3 -B Tools/notegoose_to_svg.py Exchange-extracted Exchange-ink
python3 -c "from pathlib import Path as P; print(all((P('Sample-ink') / name).read_bytes() == (P('Exchange-ink') / name).read_bytes() for name in ('000001.svg', '000002.svg')))"
```

The expected output is `True`. Both pages measure 420 × 540 pt. Page 1 contains one blue fountain pen stroke. The object transform rotates its 148 contour points by about 15° and then translates them. Page 2 contains no ink. Across the two pages, the notebook also contains one image, one shape and one text box. The ink output omits all three.

# Garnet UI Raster

`garnet-ui-raster` is the raster canvas widget for Garnet's editor modes,
built on [`garnet-ui`](../ui) over [`garnet-raster`](../raster) documents.

```crystal
require "garnet-ui-raster"

document = Garnet::Raster::Document.new(256, 256)
document.apply([Garnet::Raster::AddLayer.new("ink")] of Garnet::Raster::Operation)

canvas = Garnet::UIRaster::Canvas.new(document)
canvas.controller.layer = "ink"
canvas.controller.tool = Garnet::UIRaster::Tool::Brush
panel << canvas.entity

# Each frame, before layout:
canvas.tick(frame_time) # marching ants, sample times
```

## Pens

Pressure and tilt come with each pointer event (`UI::Event#pointer`, fed by
`UI::Plugin` or `garnet-ui-glfw`'s native pen hook). Pens and touches paint
with their reported pressure; a mouse paints at full pressure. Tilt arrives
in degrees (-90..90) and reaches `PenSample` normalized to -1..1
(`Canvas.pen_sample`). The brush cursor shows the footprint at the live
pressure while pressing and at full pressure (the largest dab) while
hovering, where a pen reports no pressure.

## What it shows

- The document's composite, zoomed and panned (`Viewport`). Magnified
  pixels sample nearest from 2× up, so pixel art stays crisp; `pixel_snap`
  keeps zoom at whole multiples. The wheel zooms around the pointer through
  fixed steps from 1/16× to 64×.
- A checkerboard behind transparency, drawn as one quad from a texture with
  one texel per cell.
- A pixel grid from `Viewport#grid_zoom` (8× by default).
- The brush footprint under the pointer (the pixel itself for
  pixel-perfect brushes, else an ellipse of the pressure-scaled size:
  live pressure while pressing, full while hovering).
- Marching ants around the selection and around a selection being dragged.

## Partial uploads

`TileCache` keeps the composite in one `Graphics::StreamingTexture` the
size of the document, and `Canvas` draws its visible part as one quad (no
seams between chunks under linear filtering). On every paint it compares
each visible 64 px tile's `Raster::Document#tile_revision` with the revision
it last composited, re-composites only stale tiles and publishes them as
rectangle updates (`StreamingTexture#update(rect, pixels)`), so renderers
upload only those rectangles. Stale tiles coalesce into horizontal runs per
tile row, stacked down rows with the same span. One sync publishes at most
`TileCache::RECT_BUDGET` (32) rectangles, half the texture's remembered
updates so a renderer a frame behind still uploads rectangles; past that,
runs widen into one span per row and then into groups of rows. The checks
are pull-based: revision counters compared each layout, with no
subscriptions.

A brush stroke across a 4096 × 4096 document (120 frames, 24 px brush)
uploads 44 KiB a frame, against 346 KiB with the previous 256 px chunk
textures; the first full sync uploads the whole document either way.

Documents are limited to `TileCache::MAX_SIZE` (16384) pixels a side, the
2D texture limit of the GPUs Garnet targets; `Canvas.new` raises
`ArgumentError` beyond it. The texture holds two CPU copies (the stream's
front and back buffers) and one GPU copy of the whole document: 128 MiB of
CPU memory at 4096 × 4096, 2 GiB at the limit.

## Tools

`Controller` turns pointer input in image coordinates into raster operations,
headlessly. `Canvas` feeds it from UI pointer events.

| Tool | Does |
| --- | --- |
| `Brush`, `Eraser`, `Pencil` | Strokes live via `Raster::Document#begin_stroke` and commits one `Stroke` on release. Each sample carries the pointer event's pen pressure and tilt (`PenSample`) and a time from `Canvas#tick`. |
| `Fill` | `flood_fill` with `tolerance` and `contiguous`. |
| `RectSelect`, `EllipseSelect`, `Lasso` | Preview while dragging (`drag_rect`, `lasso`), then `select` with `selection_mode`. |
| `MagicWand` | `select` with `shape: "wand"` on the active layer (or the composite). |
| `Eyedropper` | Picks the composite color into `color`. |
| `Pan` | Drags the view. Holding Space while the canvas has focus pans with any tool (the canvas reads it as a `UI::KeyInputHandler`, leaving other keys to the application). |

Committed operations queue up for `Controller#take_operations`, for hosts
that mirror them into an asset document or the CLI log. Document errors (a
locked layer, no active layer) land in `Controller#last_error` instead of
raising out of a UI event.

## State

No global state: the viewport, tile cache, controller and checker texture
belong to each `Canvas`.

## Testing

The specs drive the widget through `Garnet::UI::TestDriver`: pointer drags
become strokes at the right image pixels with the reported pressure, the
wheel zooms around the pointer, and only touched tiles re-upload. Building
needs what `garnet-ui` needs (a C++20 compiler and Make for Yoga, FriBidi
and libunibreak).

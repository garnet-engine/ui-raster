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
canvas.pen = Garnet::UIRaster::PenSample.new(pressure: pen_pressure) # optional, defaults to 1.0
canvas.tick(frame_time)                                            # marching ants, sample times
```

## What it shows

- The document's composite, zoomed and panned (`Viewport`). Magnified
  pixels sample nearest from 2× up, so pixel art stays crisp; `pixel_snap`
  keeps zoom at whole multiples. The wheel zooms around the pointer through
  fixed steps from 1/16× to 64×.
- A checkerboard behind transparency, drawn as one quad from a texture with
  one texel per cell.
- A pixel grid from `Viewport#grid_zoom` (8× by default).
- The brush footprint under the pointer (the pixel itself for
  pixel-perfect brushes, else an ellipse of the pressure-scaled size).
- Marching ants around the selection and around a selection being dragged.

## Partial uploads

`TileCache` splits the canvas into chunks of `chunk_tiles` × `chunk_tiles`
raster tiles (4 × 4, 256 px, by default), each a
`Graphics::StreamingTexture`. On every paint it compares each visible tile's
`Raster::Document#tile_revision` with the revision it last composited,
re-composites only stale tiles and publishes only chunks that changed. A
brush stroke re-uploads the chunks it touched, not the canvas. The checks
are pull-based: revision counters compared each layout, with no
subscriptions.

## Tools

`Controller` turns pointer input in image coordinates into raster operations,
headlessly. `Canvas` feeds it from UI pointer events.

| Tool | Does |
| --- | --- |
| `Brush`, `Eraser`, `Pencil` | Strokes live via `Raster::Document#begin_stroke` and commits one `Stroke` on release. Each sample carries the host's pen pressure and tilt (`PenSample`) and a time from `Canvas#tick`. |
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

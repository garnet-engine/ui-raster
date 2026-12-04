module Garnet::UIRaster
  # A GPU-ready copy of a document's composite, kept current by uploading
  # only what changed.
  #
  # One `Graphics::StreamingTexture` the size of the document holds the
  # composite. `#sync` compares every visible raster tile's
  # `Raster::Document#tile_revision` with the revision it last composited,
  # re-composites only stale tiles and publishes them as rectangle updates
  # (`StreamingTexture#update(rect, pixels)`), so a renderer re-uploads just
  # those rectangles. Stale tiles are coalesced: horizontal runs within a
  # tile row, merged down rows with the same span. A sync publishes at most
  # `RECT_BUDGET` rectangles; past that it widens runs into row spans and
  # then groups of rows, re-compositing the fresh tiles they cover.
  #
  # Documents are limited to `MAX_SIZE` pixels a side, the 2D texture limit
  # of the GPUs Garnet targets (Metal on Apple GPUs, Direct3D 12, and the
  # common OpenGL and Vulkan limit).
  class TileCache
    # Largest document side: GPUs cap 2D textures at 16384 texels.
    MAX_SIZE = 16384
    # Most rectangles one `#sync` publishes: half the texture's remembered
    # updates, so a renderer that misses a frame still uploads rectangles
    # instead of the whole document.
    RECT_BUDGET = Graphics::StreamingTexture::HISTORY // 2

    getter document : Raster::Document
    # The document composite. Draw `texture.region` (or a sub-region).
    getter texture : Graphics::StreamingTexture
    # Raster tiles re-composited by the last `#sync`, counting fresh tiles
    # inside coalesced rectangles.
    getter composited = 0
    # Rectangles published by the last `#sync`.
    getter uploaded = 0
    # Bytes published by the last `#sync` (rectangle area × 4).
    getter uploaded_bytes = 0_i64
    getter columns : Int32
    getter rows : Int32
    @revisions : Array(UInt64)

    def initialize(@document : Raster::Document)
      if document.width > MAX_SIZE || document.height > MAX_SIZE
        raise ArgumentError.new("Raster canvases are limited to #{MAX_SIZE}x#{MAX_SIZE} pixels (the GPU texture limit); " \
                                "this document is #{document.width}x#{document.height}")
      end
      @texture = Graphics::StreamingTexture.new(document.width, document.height)
      @columns = (document.width + Raster::TILE - 1) // Raster::TILE
      @rows = (document.height + Raster::TILE - 1) // Raster::TILE
      # The texture starts transparent, which is right for revision 0.
      @revisions = Array(UInt64).new(@columns * @rows, 0_u64)
    end

    # Brings the tiles overlapping *visible* (the whole canvas by default)
    # up to date. Returns the number of tiles re-composited.
    def sync(visible : Raster::Rect = document.bounds) : Int32
      @composited = 0
      @uploaded = 0
      @uploaded_bytes = 0_i64
      area = visible.intersect(document.bounds)
      return 0 if area.empty?
      first_column, last_column = area.x // Raster::TILE, (area.right - 1) // Raster::TILE
      runs = [] of Tuple(Int32, Int32, Int32) # {row, first column, end column (exclusive)}
      (area.y // Raster::TILE).upto((area.bottom - 1) // Raster::TILE) do |ty|
        start = nil
        first_column.upto(last_column + 1) do |tx|
          if tx <= last_column && stale?(tx, ty)
            start ||= tx
          elsif from = start
            runs << {ty, from, tx}
            start = nil
          end
        end
      end
      return 0 if runs.empty?
      coalesce(runs).each { |rect| publish(rect) }
      @composited
    end

    # Whether tile (*tx*, *ty*) changed since it was last composited.
    def stale?(tx : Int32, ty : Int32) : Bool
      @revisions[ty * @columns + tx] != document.tile_revision(tx, ty)
    end

    # Tile rectangles {column, row, columns, rows} covering *runs*, at most
    # `RECT_BUDGET` of them.
    private def coalesce(runs : Array(Tuple(Int32, Int32, Int32))) : Array(Tuple(Int32, Int32, Int32, Int32))
      rects = stack(runs)
      return rects if rects.size <= RECT_BUDGET
      # One span per tile row, from its first stale tile to its last.
      spans = [] of Tuple(Int32, Int32, Int32)
      runs.each do |(row, from, to)|
        if (last = spans.last?) && last[0] == row
          spans[-1] = {row, last[1], to}
        else
          spans << {row, from, to}
        end
      end
      rects = stack(spans)
      return rects if rects.size <= RECT_BUDGET
      # Groups of consecutive rows, each covering its rows' widest span.
      group = (spans.size + RECT_BUDGET - 1) // RECT_BUDGET
      spans.each_slice(group).map do |slice|
        from = slice.min_of(&.[1])
        to = slice.max_of(&.[2])
        {from, slice.first[0], to - from, slice.last[0] - slice.first[0] + 1}
      end.to_a
    end

    # Merges runs (sorted by row) with the same span in consecutive rows.
    private def stack(runs : Array(Tuple(Int32, Int32, Int32))) : Array(Tuple(Int32, Int32, Int32, Int32))
      rects = [] of Tuple(Int32, Int32, Int32, Int32)
      # Rectangles ending at the previous row and at this row, by span.
      above = {} of Tuple(Int32, Int32) => Int32
      here = {} of Tuple(Int32, Int32) => Int32
      row = -2
      runs.each do |(ty, from, to)|
        if ty != row
          above = ty == row + 1 ? here : {} of Tuple(Int32, Int32) => Int32
          here = {} of Tuple(Int32, Int32) => Int32
          row = ty
        end
        span = {from, to}
        if index = above[span]?
          x, y, width, height = rects[index]
          rects[index] = {x, y, width, height + 1}
          here[span] = index
        else
          rects << {from, ty, to - from, 1}
          here[span] = rects.size - 1
        end
      end
      rects
    end

    private def publish(tiles : Tuple(Int32, Int32, Int32, Int32)) : Nil
      tx, ty, columns, rows = tiles
      rows.times do |row|
        columns.times do |column|
          @revisions[(ty + row) * @columns + tx + column] = document.tile_revision(tx + column, ty + row)
        end
      end
      rect = Raster::Rect.new(tx * Raster::TILE, ty * Raster::TILE, columns * Raster::TILE, rows * Raster::TILE)
        .intersect(document.bounds)
      texture.update(Graphics::PixelRect.new(rect.x, rect.y, rect.width, rect.height), document.composite_rgba8(rect))
      @composited += columns * rows
      @uploaded += 1
      @uploaded_bytes += rect.width.to_i64 * rect.height * 4
    end
  end
end

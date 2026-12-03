module Garnet::UIRaster
  # GPU-ready copies of a document's composite, kept current by uploading
  # only what changed.
  #
  # The canvas is split into chunks of `chunk_tiles` × `chunk_tiles` raster
  # tiles, each a `Graphics::StreamingTexture`. `#sync` compares every
  # visible tile's `Raster::Document#tile_revision` with the revision it
  # last composited, re-composites only stale tiles into their chunk's
  # pixels, and publishes only chunks that changed. Painting a stroke
  # re-uploads the few chunks it touched, never the whole canvas.
  class TileCache
    # A chunk: its texture, its pixels and its tiles' composited revisions.
    class Chunk
      getter rect : Raster::Rect
      getter texture : Graphics::StreamingTexture
      getter pixels : Bytes
      getter revisions : Array(UInt64)

      def initialize(@rect : Raster::Rect, tiles : Int32)
        @texture = Graphics::StreamingTexture.new(rect.width, rect.height)
        @pixels = Bytes.new(rect.width * rect.height * 4)
        @revisions = Array(UInt64).new(tiles, 0_u64)
      end
    end

    getter document : Raster::Document
    getter chunk_tiles : Int32
    # Raster tiles re-composited by the last `#sync`.
    getter composited = 0
    # Chunks published by the last `#sync`.
    getter uploaded = 0
    @chunks = {} of Int32 => Chunk
    @columns : Int32

    def initialize(@document : Raster::Document, @chunk_tiles : Int32 = 4)
      raise ArgumentError.new("chunk_tiles must be 1 to 16") unless 1 <= chunk_tiles <= 16
      tile_columns = (document.width + Raster::TILE - 1) // Raster::TILE
      @columns = (tile_columns + chunk_tiles - 1) // chunk_tiles
    end

    def chunk_size : Int32
      chunk_tiles * Raster::TILE
    end

    # Brings the chunks overlapping *visible* (the whole canvas by
    # default) up to date. Returns the number of tiles re-composited.
    def sync(visible : Raster::Rect = document.bounds) : Int32
      @composited = 0
      @uploaded = 0
      area = visible.intersect(document.bounds)
      return 0 if area.empty?
      size = chunk_size
      (area.y // size).upto((area.bottom - 1) // size) do |cy|
        (area.x // size).upto((area.right - 1) // size) do |cx|
          chunk = chunk(cx, cy)
          changed = false
          chunk_tiles.times do |row|
            chunk_tiles.times do |column|
              tx, ty = cx * chunk_tiles + column, cy * chunk_tiles + row
              next if tx * Raster::TILE >= document.width || ty * Raster::TILE >= document.height
              index = row * chunk_tiles + column
              revision = document.tile_revision(tx, ty)
              # New chunks start transparent, which is right for revision 0.
              next if chunk.revisions[index] == revision
              composite_tile(chunk, tx, ty)
              chunk.revisions[index] = revision
              changed = true
              @composited += 1
            end
          end
          if changed
            chunk.texture.update(chunk.pixels)
            @uploaded += 1
          end
        end
      end
      @composited
    end

    # Each chunk created so far.
    def each_chunk(& : Chunk ->) : Nil
      @chunks.each_value { |chunk| yield chunk }
    end

    def chunk_count : Int32
      @chunks.size
    end

    private def chunk(cx : Int32, cy : Int32) : Chunk
      @chunks[cy * @columns + cx] ||= begin
        rect = Raster::Rect.new(cx * chunk_size, cy * chunk_size, chunk_size, chunk_size).intersect(document.bounds)
        Chunk.new(rect, chunk_tiles * chunk_tiles)
      end
    end

    private def composite_tile(chunk : Chunk, tx : Int32, ty : Int32) : Nil
      tile = Raster::Rect.new(tx * Raster::TILE, ty * Raster::TILE, Raster::TILE, Raster::TILE).intersect(document.bounds)
      bytes = document.composite_rgba8(tile)
      row_bytes = tile.width * 4
      tile.height.times do |row|
        target = ((tile.y - chunk.rect.y + row) * chunk.rect.width + (tile.x - chunk.rect.x)) * 4
        chunk.pixels[target, row_bytes].copy_from(bytes[row * row_bytes, row_bytes])
      end
    end
  end
end

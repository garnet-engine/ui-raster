require "./spec_helper"

describe UIR::TileCache do
  it "re-composites and uploads only tiles whose revision moved" do
    document = document_with_layer(512, 256)
    cache = UIR::TileCache.new(document)
    cache.sync.should eq(32)
    cache.uploaded.should eq(2)
    cache.chunk_count.should eq(2)
    cache.sync.should eq(0)
    cache.uploaded.should eq(0)

    textures = [] of Garnet::Graphics::StreamingTexture
    cache.each_chunk { |chunk| textures << chunk.texture }
    revisions = textures.map(&.revision)
    document.apply([R::FillRect.new("ink", R::Rect.new(300, 10, 4, 4), R::PaintColor.new(red))] of R::Operation)
    cache.sync.should eq(1)
    cache.uploaded.should eq(1)
    textures.map(&.revision).should eq([revisions[0], revisions[1] + 1])
    chunk = nil.as(UIR::TileCache::Chunk?)
    cache.each_chunk { |entry| chunk = entry if entry.rect.x == 256 }
    pixels = chunk.not_nil!.pixels
    pixels[((10 * 256) + (300 - 256)) * 4, 4].should eq(Bytes[255, 0, 0, 255])

    document.undo
    cache.sync.should eq(1)
    pixels[((10 * 256) + (300 - 256)) * 4 + 3].should eq(0)

    document.apply([R::SetLayer.new("ink", opacity: 0.5_f32)] of R::Operation)
    cache.sync.should eq(32)
  end

  it "syncs only the visible part of large canvases" do
    document = document_with_layer(1024, 1024)
    cache = UIR::TileCache.new(document, chunk_tiles: 2)
    cache.sync(R::Rect.new(0, 0, 100, 100)).should eq(4)
    cache.chunk_count.should eq(1)
    expect_raises(ArgumentError) { UIR::TileCache.new(document, chunk_tiles: 0) }
  end
end

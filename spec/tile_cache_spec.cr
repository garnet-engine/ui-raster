require "./spec_helper"

# The rectangles a renderer would upload since revision *since*.
private def uploads(cache : UIR::TileCache, since : UInt64) : Array(Garnet::Graphics::PixelRect)
  rects = [] of Garnet::Graphics::PixelRect
  cache.texture.upload_since(since) { |_, rect| rects << rect }
  rects
end

private def fill(document : R::Document, x : Int32, y : Int32, width = 4, height = 4) : Nil
  document.apply([R::FillRect.new("ink", R::Rect.new(x, y, width, height), R::PaintColor.new(red))] of R::Operation)
end

private def texel(cache : UIR::TileCache, x : Int32, y : Int32) : Bytes
  pixel = Bytes.new(4)
  cache.texture.upload_since(0_u64) do |pixels, _|
    pixel.copy_from(pixels[(y * cache.document.width + x) * 4, 4])
  end
  pixel
end

describe UIR::TileCache do
  it "keeps one document-sized texture and re-composites only tiles whose revision moved" do
    document = document_with_layer(512, 256)
    cache = UIR::TileCache.new(document)
    cache.texture.width.should eq(512)
    cache.texture.height.should eq(256)
    {cache.columns, cache.rows}.should eq({8, 4})
    cache.sync.should eq(32)
    # Every tile was stale: one rectangle covers them.
    cache.uploaded.should eq(1)
    cache.uploaded_bytes.should eq(512 * 256 * 4)
    cache.sync.should eq(0)
    cache.uploaded.should eq(0)

    revision = cache.texture.revision
    fill(document, 300, 10)
    cache.stale?(4, 0).should be_true
    cache.sync.should eq(1)
    cache.stale?(4, 0).should be_false
    cache.texture.revision.should eq(revision + 1)
    cache.uploaded_bytes.should eq(64 * 64 * 4)
    uploads(cache, revision).should eq([Garnet::Graphics::PixelRect.new(256, 0, 64, 64)])
    texel(cache, 300, 10).should eq(Bytes[255, 0, 0, 255])
    texel(cache, 299, 10)[3].should eq(0)

    document.undo
    cache.sync.should eq(1)
    texel(cache, 300, 10)[3].should eq(0)

    document.apply([R::SetLayer.new("ink", opacity: 0.5_f32)] of R::Operation)
    cache.sync.should eq(32)
    cache.uploaded.should eq(1)
  end

  it "coalesces stale tiles into row runs stacked down rows" do
    document = document_with_layer(512, 512)
    cache = UIR::TileCache.new(document)
    cache.sync
    revision = cache.texture.revision
    # Tiles 1 and 2 of rows 1 and 2 (one 2x2 block), tile 5 of row 1.
    fill(document, 64, 64, 128, 128)
    fill(document, 330, 70)
    cache.sync.should eq(5)
    uploads(cache, revision).should eq([
      Garnet::Graphics::PixelRect.new(64, 64, 128, 128),
      Garnet::Graphics::PixelRect.new(320, 64, 64, 64),
    ])
  end

  it "stays within its rectangle budget by widening runs, then grouping rows" do
    document = document_with_layer(384, 4096)
    cache = UIR::TileCache.new(document)
    cache.sync
    # Alternate tiles of every row's first four: 128 runs, 64 row spans,
    # then 32 groups of two rows.
    64.times { |ty| 2.times { |i| fill(document, (i * 2 + ty % 2) * 64 + 1, ty * 64 + 1, 1, 1) } }
    revision = cache.texture.revision
    cache.sync.should eq(256)
    cache.uploaded.should eq(UIR::TileCache::RECT_BUDGET)
    rects = uploads(cache, revision)
    rects.size.should eq(UIR::TileCache::RECT_BUDGET)
    rects.first.should eq(Garnet::Graphics::PixelRect.new(0, 0, 256, 128))
    64.times { |ty| 6.times { |tx| cache.stale?(tx, ty).should be_false } }
    texel(cache, 1, 1).should eq(Bytes[255, 0, 0, 255])
    texel(cache, 65, 65).should eq(Bytes[255, 0, 0, 255])
    texel(cache, 2, 1)[3].should eq(0)

    # 40 runs in 20 rows: each row's runs widen into its span.
    20.times { |ty| 2.times { |i| fill(document, (i * 2 + ty % 2) * 64 + 3, ty * 64 + 3, 1, 1) } }
    cache.sync.should eq(20 * 3)
    cache.uploaded.should eq(20)

    # Fewer runs publish as they are.
    fill(document, 10, 10)
    fill(document, 200, 10)
    revision = cache.texture.revision
    cache.sync.should eq(2)
    uploads(cache, revision).should eq([Garnet::Graphics::PixelRect.new(0, 0, 64, 64), Garnet::Graphics::PixelRect.new(192, 0, 64, 64)])
    # A renderer that missed more updates than the texture remembers
    # uploads the whole frame.
    uploads(cache, 0_u64).should eq([Garnet::Graphics::PixelRect.new(0, 0, 384, 4096)])
  end

  it "syncs only the visible part of large canvases" do
    document = document_with_layer(1024, 1024)
    cache = UIR::TileCache.new(document)
    cache.sync(R::Rect.new(0, 0, 100, 100)).should eq(4)
    cache.uploaded_bytes.should eq(128 * 128 * 4)
    cache.stale?(2, 2).should be_true
    cache.sync(R::Rect.new(2000, 2000, 10, 10)).should eq(0)
  end

  it "rejects documents larger than the GPU texture limit" do
    expect_raises(ArgumentError, /16384/) { UIR::TileCache.new(R::Document.new(UIR::TileCache::MAX_SIZE + 1, 8)) }
  end
end

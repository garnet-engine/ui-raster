require "./spec_helper"

describe UIR::Viewport do
  it "maps between image and view units" do
    viewport = UIR::Viewport.new
    viewport.zoom = 4.0
    viewport.pan_by(10.0, 20.0)
    viewport.to_view(3.0, 5.0).should eq({22.0, 40.0})
    viewport.to_image(22.0, 40.0).should eq({3.0, 5.0})
    viewport.visible_rect(40.0, 40.0).should eq(R::Rect.new(-3, -5, 11, 10))
  end

  it "zooms around a fixed point through the zoom steps" do
    viewport = UIR::Viewport.new
    before = viewport.to_image(50.0, 30.0)
    viewport.zoom_in(50.0, 30.0)
    viewport.zoom.should eq(1.5)
    viewport.to_image(50.0, 30.0).should eq(before)
    viewport.zoom_out(50.0, 30.0)
    viewport.zoom_out(50.0, 30.0)
    viewport.zoom.should eq(2.0 / 3)
    viewport.zoom = 1000.0
    viewport.zoom.should eq(64.0)
    viewport.nearest?.should be_true
    viewport.grid_visible?.should be_true
    viewport.zoom = 1.0
    viewport.nearest?.should be_false
    viewport.grid_visible?.should be_false
  end

  it "fits and snaps to whole zooms for pixel art" do
    viewport = UIR::Viewport.new
    viewport.fit(64, 32, 200.0, 100.0)
    viewport.zoom.should eq(68.0 / 32)
    viewport.pixel_snap = true
    viewport.fit(64, 32, 200.0, 100.0)
    viewport.zoom.should eq(2.0)
    viewport.to_view(0.0, 0.0).should eq({36.0, 18.0})
    viewport.zoom = 2.6
    viewport.zoom.should eq(3.0)
    revision = viewport.revision
    viewport.pan_by(1.0, 0.0)
    viewport.revision.should be > revision
  end
end

describe UIR::Overlay do
  it "outlines pixel and round brushes in view units" do
    viewport = UIR::Viewport.new
    viewport.zoom = 4.0
    pixel = UIR::Overlay.brush_outline(R::Brush.builtin("pixel").not_nil!, 2.5, 3.5, viewport)
    pixel.should eq([{8.0, 12.0}, {12.0, 12.0}, {12.0, 16.0}, {8.0, 16.0}])
    round = UIR::Overlay.brush_outline(R::Brush.new(size: 10.0), 10.0, 10.0, viewport)
    round.each { |(x, y)| ::Math.sqrt((x - 40) ** 2 + (y - 40) ** 2).should be_close(20.0, 1e-6) }
    soft = R::Brush.new(size: 10.0)
    soft.size_pressure = R::Curve.linear
    light = UIR::Overlay.brush_outline(soft, 10.0, 10.0, viewport, 0.5)
    light.first[0].should be_close(50.0, 1e-6)
  end

  it "dashes selection edges and marches them with the phase" do
    viewport = UIR::Viewport.new
    edges = [{0, 0, 20, 0}]
    ants = UIR::Overlay.ants(edges, viewport, 0.0)
    ants.sum(&.length).should be_close(20.0, 1e-6)
    ants.map(&.dark).should eq([true, false, true, false, true])
    moved = UIR::Overlay.ants(edges, viewport, 2.0)
    moved.first.length.should be_close(2.0, 1e-6)
    moved.sum(&.length).should be_close(20.0, 1e-6)
  end

  it "draws the pixel grid only at high zoom" do
    viewport = UIR::Viewport.new
    UIR::Overlay.grid(viewport, 4, 4, 100.0, 100.0).should be_empty
    viewport.zoom = 8.0
    lines = UIR::Overlay.grid(viewport, 4, 4, 100.0, 100.0)
    lines.size.should eq(10)
    lines.first.should eq(UIR::Overlay::Segment.new(0.0, 0.0, 0.0, 32.0))
  end
end

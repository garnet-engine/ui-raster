require "./spec_helper"

private def mount(document : R::Document, width = 200_f32, height = 200_f32) : Tuple(UIR::Canvas, Garnet::UI::TestDriver)
  root = Garnet::UI::Widgets.panel(Garnet::UI::Style.new(layout: Garnet::Layout::Style.new(grow: 1_f32)))
  canvas = UIR::Canvas.new(document)
  root << canvas.entity
  {canvas, Garnet::UI::TestDriver.new(root, width, height)}
end

describe UIR::Canvas do
  it "fits the image, streams its tiles and draws them" do
    document = document_with_layer
    canvas, driver = mount(document)
    canvas.viewport.zoom.should eq(168.0 / 64)
    canvas.image_rect.should eq({16.0, 16.0, 168.0, 168.0})
    canvas.tiles.chunk_count.should eq(1)
    driver.frame.drawing.size.should be > 0
    driver.frame.accessibility.count { |node| node.test_id == "raster-canvas" }.should eq(1)
  ensure
    driver.try &.close
  end

  it "turns a pointer drag into a stroke at image coordinates, with pen pressure" do
    document = document_with_layer
    canvas, driver = mount(document)
    canvas.controller.layer = "ink"
    canvas.controller.color = R::PaintColor.new(red)
    canvas.pen = UIR::PenSample.new(0.25)
    zoom = canvas.viewport.zoom
    driver.router.move(16_f32 + 10 * zoom, 16_f32 + 10 * zoom)
    driver.router.down
    canvas.tick(16.milliseconds)
    driver.router.move(16_f32 + 40 * zoom, 16_f32 + 10 * zoom)
    driver.router.up
    driver.refresh
    image = document.pixel_layer("ink").image
    image[10, 10].should eq(red)
    image[25, 10].should eq(red)
    image[10, 30].a.should eq(0_f32)
    stroke = canvas.controller.take_operations.first.as(R::Stroke)
    stroke.points.first.pressure.should eq(0.25)
    stroke.points.last.time.should eq(16.0)
    canvas.tiles.composited.should eq(1)
    canvas.tiles.uploaded.should eq(1)
  ensure
    driver.try &.close
  end

  it "zooms around the pointer with the wheel and pans with the pan tool" do
    document = document_with_layer
    canvas, driver = mount(document)
    canvas.controller.tool = UIR::Tool::Pan
    driver.router.move(100_f32, 100_f32)
    driver.router.down
    driver.router.up
    before = canvas.viewport.to_image(100.0, 100.0)
    driver.router.wheel(100_f32, 100_f32, -1_f32)
    canvas.viewport.zoom.should eq(3.0)
    canvas.viewport.to_image(100.0, 100.0)[0].should be_close(before[0], 1e-9)
    driver.router.move(100_f32, 100_f32)
    driver.router.down
    driver.router.move(130_f32, 90_f32)
    driver.router.up
    canvas.viewport.to_image(130.0, 90.0)[0].should be_close(before[0], 1e-9)
    document.pixel_layer("ink").image.tile_count.should eq(0)

    canvas.controller.tool = UIR::Tool::Brush
    canvas.controller.layer = "ink"
    driver.router.focus_entity(canvas.entity).should be_true
    driver.router.key(Garnet::UI::KeyStroke.new(:space, :press)).should be_true
    canvas.space_held?.should be_true
    driver.router.down
    driver.router.move(150_f32, 90_f32)
    driver.router.up
    document.pixel_layer("ink").image.tile_count.should eq(0)
    driver.router.key(Garnet::UI::KeyStroke.new(:space, :release))
    canvas.space_held?.should be_false
    # Other keys are left to the application.
    driver.press(:b).should be_false
    driver.router.editing_text?.should be_false
  ensure
    driver.try &.close
  end

  it "shows the brush cursor, previews selections and marches the ants" do
    document = document_with_layer
    canvas, driver = mount(document)
    canvas.cursor_overlay.should be_empty
    driver.router.move(100_f32, 100_f32)
    canvas.hover.should_not be_nil
    canvas.cursor_overlay.size.should be > 8
    driver.router.move(300_f32, 300_f32) # outside: hover leaves
    canvas.controller.tool = UIR::Tool::RectSelect
    canvas.cursor_overlay.should be_empty

    zoom = canvas.viewport.zoom
    driver.router.move(16_f32 + 4 * zoom, 16_f32 + 4 * zoom)
    driver.router.down
    driver.router.move(16_f32 + 20 * zoom, 16_f32 + 12 * zoom)
    canvas.selection_overlay.should_not be_empty
    driver.router.up
    document.selection.bounds.should eq(R::Rect.new(4, 4, 16, 8))
    first = canvas.selection_overlay
    first.should_not be_empty
    canvas.tick(250.milliseconds)
    canvas.ants_phase.should eq(2.0)
    canvas.selection_overlay.should_not eq(first)
    driver.refresh
  ensure
    driver.try &.close
  end

  it "rejects a controller for another document" do
    expect_raises(ArgumentError) { UIR::Canvas.new(document_with_layer, UIR::Controller.new(document_with_layer)) }
  end
end

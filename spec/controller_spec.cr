require "./spec_helper"

describe UIR::Controller do
  it "paints a live stroke that replays to the same pixels" do
    document = document_with_layer
    controller = UIR::Controller.new(document)
    controller.layer = "ink"
    controller.color = R::PaintColor.new(red)
    controller.press(5.0, 5.0, UIR::PenSample.new(0.5), 0.0)
    document.pixel_layer("ink").image[5, 5].a.should be > 0
    controller.drag(30.0, 20.0, UIR::PenSample.new(0.8, 0.1, -0.2), 16.0)
    controller.release(50.0, 40.0, UIR::PenSample.new(1.0), 32.0)
    operations = controller.take_operations
    operations.size.should eq(1)
    stroke = operations.first.as(R::Stroke)
    stroke.points.map(&.pressure).should eq([0.5, 0.8, 1.0])
    stroke.points[1].tilt_x.should eq(0.1)
    stroke.points.last.time.should eq(32.0)
    controller.take_operations.should be_empty

    replay = document_with_layer
    replay.apply_json([JSON.parse(stroke.to_json)])
    replay.pixel_layer("ink").image.checksum.should eq(document.pixel_layer("ink").image.checksum)
    document.undo
    document.pixel_layer("ink").image.tile_count.should eq(0)
  end

  it "erases, draws pixel lines and seeds each stroke differently" do
    document = document_with_layer
    document.apply([R::FillRect.new("ink", document.bounds, R::PaintColor.new(red))] of R::Operation)
    controller = UIR::Controller.new(document)
    controller.layer = "ink"
    controller.tool = UIR::Tool::Eraser
    controller.press(10.0, 10.0)
    controller.release(10.0, 10.0)
    document.pixel_layer("ink").image[10, 10].a.should eq(0_f32)
    controller.tool = UIR::Tool::Pencil
    controller.press(0.5, 60.5)
    controller.drag(5.5, 60.5)
    controller.release(5.5, 60.5)
    strokes = controller.take_operations.map(&.as(R::Stroke))
    strokes.map(&.seed).should eq([0_u64, 1_u64])
    strokes.last.brush.resolve(document).pixel_perfect?.should be_true
  end

  it "selects with rectangles, ellipses, lassos and the wand, previewing drags" do
    document = document_with_layer
    controller = UIR::Controller.new(document)
    controller.tool = UIR::Tool::RectSelect
    controller.press(2.0, 3.0)
    controller.drag(10.2, 8.0)
    controller.drag_rect.should eq(R::Rect.new(2, 3, 9, 5))
    controller.release(10.0, 8.0)
    controller.drag_rect.should be_nil
    document.selection.bounds.should eq(R::Rect.new(2, 3, 8, 5))

    controller.tool = UIR::Tool::EllipseSelect
    controller.selection_mode = R::SelectionMode::Add
    controller.press(20.0, 20.0)
    controller.release(40.0, 40.0)
    document.selection.weight(30, 30).should eq(1_f32)
    document.selection.weight(5, 5).should eq(1_f32)

    controller.tool = UIR::Tool::Lasso
    controller.selection_mode = R::SelectionMode::Replace
    controller.press(0.0, 0.0)
    controller.drag(20.0, 0.0)
    controller.lasso.size.should eq(2)
    controller.release(0.0, 20.0)
    document.selection.weight(3, 3).should eq(1_f32)
    document.selection.weight(30, 30).should eq(0_f32)

    controller.tool = UIR::Tool::RectSelect
    controller.press(5.0, 5.0)
    controller.release(5.0, 5.0)
    document.selection.active?.should be_false

    document.apply([R::FillRect.new("ink", R::Rect.new(0, 0, 16, 16), R::PaintColor.new(red))] of R::Operation)
    controller.tool = UIR::Tool::MagicWand
    controller.layer = "ink"
    controller.press(3.0, 3.0)
    controller.release(3.0, 3.0)
    document.selection.bounds.should eq(R::Rect.new(0, 0, 16, 16))
    controller.take_operations.map(&.as(R::Select).shape).should eq(%w[rect ellipse polygon none wand])
  end

  it "fills, picks colors and reports errors instead of raising" do
    document = document_with_layer
    controller = UIR::Controller.new(document)
    controller.tool = UIR::Tool::Fill
    controller.press(1.0, 1.0)
    controller.last_error.not_nil!.message.should eq("No active layer")
    controller.layer = "ink"
    controller.color = R::PaintColor.new(red)
    controller.press(1.0, 1.0)
    controller.release(1.0, 1.0)
    controller.last_error.should be_nil
    document.pixel_layer("ink").image[63, 63].should eq(red)

    controller.color = R::PaintColor.new(R::RGBA::WHITE)
    controller.tool = UIR::Tool::Eyedropper
    controller.press(2.0, 2.0)
    controller.release(2.0, 2.0)
    controller.color.rgba.should eq(red)

    document.apply([R::SetLayer.new("ink", locked: true)] of R::Operation)
    controller.tool = UIR::Tool::Brush
    controller.press(5.0, 5.0)
    controller.last_error.not_nil!.code.should eq("layer_locked")
    controller.drag(9.0, 9.0)
    controller.release(9.0, 9.0)
    controller.active?.should be_false
    document.apply([R::SetLayer.new("ink", locked: false)] of R::Operation)
    controller.press(5.0, 5.0)
    controller.cancel
    document.can_redo?.should be_false
    controller.press(5.0, 5.0)
    controller.release(5.0, 5.0)
    controller.last_error.should be_nil
  end
end

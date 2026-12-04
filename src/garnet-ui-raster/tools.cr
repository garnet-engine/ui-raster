module Garnet::UIRaster
  # The canvas tools.
  enum Tool
    Brush
    Eraser
    Pencil
    Fill
    RectSelect
    EllipseSelect
    Lasso
    MagicWand
    Eyedropper
    Pan
  end

  # One pen sample: pressure 0..1 and tilt normalized to -1..1 (degrees / 90,
  # see `Canvas.pen_sample`). The defaults, full pressure and no tilt, are
  # what a mouse paints with.
  record PenSample, pressure : Float64 = 1.0, tilt_x : Float64 = 0.0, tilt_y : Float64 = 0.0

  # Turns pointer input in image coordinates into raster operations on a
  # document. Headless; `Canvas` feeds it from UI pointer events.
  #
  # Painting tools stroke live through `Raster::Document#begin_stroke`, so
  # the canvas updates as the pen moves, and commit one `Raster::Stroke` on
  # release. Selection tools preview their shape while dragging and apply a
  # `Raster::Select` on release. Every committed operation is also queued
  # for `#take_operations`, for hosts that mirror them elsewhere (an asset
  # document log, a collaboration channel).
  #
  # Errors from the document (a locked layer, no active layer) are kept in
  # `#last_error` instead of raised, since they surface from UI events.
  class Controller
    getter document : Raster::Document
    property tool : Tool = Tool::Brush
    # The layer painting tools draw on.
    property layer : String? = nil
    property brush : Raster::Brush = Raster::Brush.builtin("round_hard") || Raster::Brush.new
    property eraser : Raster::Brush = Raster::Brush.builtin("eraser") || Raster::Brush.new(erase: true)
    property pencil : Raster::Brush = Raster::Brush.builtin("pixel") || Raster::Brush.new(size: 1.0, pixel_perfect: true)
    property color : Raster::PaintColor = Raster::PaintColor.new(Raster::RGBA::BLACK)
    property selection_mode : Raster::SelectionMode = Raster::SelectionMode::Replace
    # 0 to 255, for the fill and magic wand.
    property tolerance : Int32 = 0
    property? contiguous : Bool = true
    # Strokes continue across the image edges, for tiling art.
    property? wrap : Bool = false
    # Paint the layer's mask instead of its pixels.
    property? mask_target : Bool = false
    getter last_error : Raster::Error? = nil
    # The selection shape being dragged, in image units, for previews.
    getter drag_rect : Raster::Rect? = nil
    getter lasso = [] of Tuple(Float64, Float64)
    @session : Raster::StrokeSession? = nil
    @start : Tuple(Float64, Float64)? = nil
    @queue = [] of Raster::Operation
    @strokes = 0_u64

    def initialize(@document : Raster::Document)
    end

    # Whether a press is in progress.
    def active? : Bool
      !@start.nil?
    end

    # The brush the current tool paints with, if it paints.
    def active_brush : Raster::Brush?
      case tool
      when .brush?  then brush
      when .eraser? then eraser
      when .pencil? then pencil
      end
    end

    # Operations committed since the last call.
    def take_operations : Array(Raster::Operation)
      result = @queue
      @queue = [] of Raster::Operation
      result
    end

    def press(x : Float64, y : Float64, pen : PenSample = PenSample.new, time : Float64 = 0.0) : Nil
      @last_error = nil
      @start = {x, y}
      guard do
        case tool
        when .brush?, .eraser?, .pencil?
          begin_stroke(x, y, pen, time)
        when .fill?
          commit(Raster::FloodFill.new(active_layer, {x.floor.to_i, y.floor.to_i}, color, tolerance: tolerance,
            contiguous: contiguous?, target: mask_target? ? "mask" : "pixels"))
        when .magic_wand?
          commit(Raster::Select.new("wand", mode_name, at: {x.floor.to_i, y.floor.to_i}, tolerance: tolerance,
            contiguous: contiguous?, layer: layer))
        when .eyedropper?
          pick(x, y)
        when .lasso?
          @lasso = [{x, y}]
        when .rect_select?, .ellipse_select?
          @drag_rect = Raster::Rect.new(x.floor.to_i, y.floor.to_i, 0, 0)
        end
      end
    end

    def drag(x : Float64, y : Float64, pen : PenSample = PenSample.new, time : Float64 = 0.0) : Nil
      start = @start || return
      guard do
        case tool
        when .brush?, .eraser?, .pencil?
          @session.try(&.add(point(x, y, pen, time)))
        when .lasso?
          @lasso << {x, y} unless @lasso.last? == {x, y}
        when .rect_select?, .ellipse_select?
          @drag_rect = rect_between(start, {x, y})
        when .eyedropper?
          pick(x, y)
        end
      end
    end

    def release(x : Float64, y : Float64, pen : PenSample = PenSample.new, time : Float64 = 0.0) : Nil
      start = @start || return
      @start = nil
      guard do
        case tool
        when .brush?, .eraser?, .pencil?     then finish_stroke(x, y, pen, time)
        when .rect_select?, .ellipse_select? then finish_shape(rect_between(start, {x, y}))
        when .lasso?                         then finish_lasso(x, y)
        end
      end
    end

    # Abandons a press in progress (pointer cancel, focus loss).
    def cancel : Nil
      @start = nil
      @session.try(&.cancel)
      @session = nil
      @drag_rect = nil
      @lasso = [] of Tuple(Float64, Float64)
    end

    private def begin_stroke(x : Float64, y : Float64, pen : PenSample, time : Float64) : Nil
      paint = active_brush || return
      stroke = Raster::Stroke.new(active_layer, Raster::BrushRef.new(paint), color,
        seed: @strokes, target: mask_target? ? "mask" : "pixels", wrap: wrap?)
      @strokes += 1
      session = @document.begin_stroke(stroke)
      @session = session
      session.add(point(x, y, pen, time))
    end

    private def finish_stroke(x : Float64, y : Float64, pen : PenSample, time : Float64) : Nil
      session = @session || return
      @session = nil
      session.add(point(x, y, pen, time)) unless session.operation.points.last?.try { |last| last.x == x && last.y == y }
      if operation = session.commit
        @queue << operation
      end
    end

    private def finish_shape(rect : Raster::Rect) : Nil
      @drag_rect = nil
      if rect.empty?
        commit(Raster::Select.new("none")) if selection_mode.replace?
      else
        commit(Raster::Select.new(tool.rect_select? ? "rect" : "ellipse", mode_name, rect: rect))
      end
    end

    private def finish_lasso(x : Float64, y : Float64) : Nil
      @lasso << {x, y} unless @lasso.last? == {x, y}
      points = @lasso
      @lasso = [] of Tuple(Float64, Float64)
      commit(Raster::Select.new("polygon", mode_name, points: points)) if points.size >= 3
    end

    private def guard(&) : Nil
      yield
    rescue error : Raster::Error
      @last_error = error
      @session.try(&.cancel)
      @session = nil
    end

    private def commit(operation : Raster::Operation) : Nil
      @document.apply([operation] of Raster::Operation)
      @queue << operation
    end

    private def active_layer : String
      layer || raise Raster::Error.new("invalid_value", "No active layer", path: "layer")
    end

    private def mode_name : String
      selection_mode.to_s.downcase
    end

    private def point(x : Float64, y : Float64, pen : PenSample, time : Float64) : Raster::StrokePoint
      Raster::StrokePoint.new(x, y, pen.pressure.clamp(0.0, 1.0), pen.tilt_x.clamp(-1.0, 1.0), pen.tilt_y.clamp(-1.0, 1.0), time)
    end

    private def pick(x : Float64, y : Float64) : Nil
      px, py = x.floor.to_i, y.floor.to_i
      return unless @document.bounds.contains?(px, py)
      pixel = @document.composite(Raster::Rect.new(px, py, 1, 1))
      @color = Raster::PaintColor.new(Raster::RGBA.new(pixel[0], pixel[1], pixel[2], pixel[3]))
    end

    private def rect_between(a : Tuple(Float64, Float64), b : Tuple(Float64, Float64)) : Raster::Rect
      x0, x1 = {a[0], b[0]}.min.floor.to_i, {a[0], b[0]}.max.ceil.to_i
      y0, y1 = {a[1], b[1]}.min.floor.to_i, {a[1], b[1]}.max.ceil.to_i
      Raster::Rect.from_bounds(x0, y0, x1, y1)
    end
  end
end

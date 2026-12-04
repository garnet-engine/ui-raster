module Garnet::UIRaster
  # A raster canvas widget on Garnet UI: shows a `Raster::Document` with
  # zoom (nearest sampling when magnified), pan, a checkerboard behind
  # transparency, a pixel grid at high zoom, the brush cursor outline and
  # marching ants around the selection, and turns pointer input into
  # raster operations through its `Controller`.
  #
  # ```
  # canvas = UIRaster::Canvas.new(document)
  # canvas.controller.layer = "ink"
  # panel << canvas.entity
  # # each frame, before layout:
  # canvas.tick(frame_time)
  # ```
  #
  # Pen pressure and tilt come with each pointer event (`UI::Event#pointer`):
  # pens and touches paint with their reported pressure, a mouse at full
  # pressure. Tilt is normalized from degrees to -1..1.
  #
  # Drawing is pull-based: each layout re-checks the document's tile
  # revisions and uploads only stale tiles of the one document texture
  # (see `TileCache`). Wheel zooms
  # around the pointer; the `Pan` tool, or dragging while Space is held,
  # drags the view. The canvas takes focus on press and reads Space as a
  # `UI::KeyInputHandler`; other keys reach the application.
  class Canvas
    include Garnet::UI::KeyInputHandler

    alias U = Garnet::UI
    alias L = Garnet::Layout
    alias G = Garnet::Graphics

    getter entity : Entity
    getter document : Raster::Document
    getter controller : Controller
    getter viewport : Viewport
    getter tiles : TileCache
    # The pen state of the latest pointer event over the canvas.
    getter pen : PenSample = PenSample.new
    property? show_grid : Bool = true
    property? show_checkerboard : Bool = true
    # Whether Space is held while the canvas has focus: drags pan whatever the tool.
    getter? space_held : Bool = false
    property background : Garnet::Color = Garnet::Color.new(0.16, 0.17, 0.19)
    property checker_light : Garnet::Color = Garnet::Color.new(0.8, 0.8, 0.8)
    property checker_dark : Garnet::Color = Garnet::Color.new(0.6, 0.6, 0.6)
    property grid_color : Garnet::Color = Garnet::Color.new(0, 0, 0, 0.25)
    property ants_dark : Garnet::Color = Garnet::Color.new(0, 0, 0)
    property ants_light : Garnet::Color = Garnet::Color.new(1, 1, 1)
    # Marching speed in view units per second.
    property ants_speed : Float64 = 8.0
    getter ants_phase = 0.0
    # The image point under the pointer, if it is over the canvas.
    getter hover : Tuple(Float64, Float64)? = nil
    getter view_width = 0.0
    getter view_height = 0.0
    @time = 0.0
    @pressing = false
    @panning : Tuple(Float64, Float64)? = nil
    @origin = {0.0, 0.0}
    @fitted = false
    @outline = [] of Tuple(Int32, Int32, Int32, Int32)
    @outline_revision = UInt64::MAX
    @checker : G::Texture? = nil
    @checker_size = {0, 0}

    # Raises `ArgumentError` for a document larger than
    # `TileCache::MAX_SIZE` on a side.
    def initialize(@document : Raster::Document, @controller : Controller = Controller.new(document), *,
                   test_id : String = "raster-canvas")
      raise ArgumentError.new("The controller edits another document") unless @controller.document.same?(document)
      @viewport = Viewport.new
      @tiles = TileCache.new(document)
      @entity = U::Widgets.panel(U::Style.new(
        layout: L::Style.new(grow: 1_f32, min_width: 0_f32, min_height: 0_f32, basis: 0_f32),
        clip: true, rounded_clip: false))
      @entity << U::Interactive.new
      @entity << U::KeyInputHost.new(self)
      @entity << U::CursorHint.new(U::CursorShape::Crosshair, U::CursorShape::Crosshair)
      @entity << U::Semantics.new(U::Role::Image, "Raster canvas", test_id: test_id)
      @entity << U::WheelHandler.new { |x, y, _dx, dy| wheel(x, y, dy) }
      @entity << U::ContentPaint.new { |canvas, width, height| paint(canvas, width, height) }
      wire_events
    end

    # Advances the marching ants and the clock that timestamps pen samples.
    def tick(delta : Time::Span) : Nil
      seconds = delta.total_seconds
      @time += seconds * 1000.0
      @ants_phase = (@ants_phase + seconds * ants_speed) % 1_000_000.0
    end

    # Space pans while held; the canvas claims it (without a command
    # modifier) and leaves every other key to the application.
    def handle_key(stroke : U::KeyStroke) : Bool
      return false if !stroke.key.space? || stroke.primary?
      @space_held = stroke.down?
      true
    end

    # Fits the whole image in the view on the next paint.
    def fit : Nil
      @fitted = false
    end

    # The view rectangle (x, y, width, height) the image covers.
    def image_rect : Tuple(Float64, Float64, Float64, Float64)
      x, y = viewport.to_view(0.0, 0.0)
      {x, y, document.width * viewport.zoom, document.height * viewport.zoom}
    end

    # The pen sample of a pointer event: a pen's or touch's pressure (a
    # mouse paints at full pressure) and its tilt in degrees / 90.
    def self.pen_sample(pointer : Garnet::Input::PointerInfo) : PenSample
      pressure = pointer.type.mouse? ? 1.0 : pointer.pressure.to_f
      PenSample.new(pressure, pointer.tilt_x / 90.0, pointer.tilt_y / 90.0)
    end

    private def wire_events : Nil
      state = @entity[U::Interactive].state
      state.on(:pointer_down) do |event|
        @pen = Canvas.pen_sample(event.pointer)
        position = event.local_position || next
        @origin = {event.x.to_f - position[0], event.y.to_f - position[1]}
        @pressing = true
        if space_held? || controller.tool.pan?
          @panning = {position[0].to_f, position[1].to_f}
        else
          x, y = viewport.to_image(position[0].to_f, position[1].to_f)
          @hover = {x, y}
          controller.press(x, y, pen, @time)
        end
      end
      state.on(:pointer_move) do |event|
        @pen = Canvas.pen_sample(event.pointer)
        position = event.local_position || next
        lx, ly = position[0].to_f, position[1].to_f
        x, y = viewport.to_image(lx, ly)
        @hover = {x, y}
        next unless @pressing
        if last = @panning
          viewport.pan_by(lx - last[0], ly - last[1])
          @panning = {lx, ly}
        else
          controller.drag(x, y, pen, @time)
        end
      end
      state.on(:pointer_up) do |event|
        next unless @pressing
        @pen = Canvas.pen_sample(event.pointer)
        @pressing = false
        if @panning
          @panning = nil
        elsif position = event.local_position
          x, y = viewport.to_image(position[0].to_f, position[1].to_f)
          controller.release(x, y, pen, @time)
        else
          controller.cancel
        end
      end
      state.on(:pointer_cancel) do |_event|
        @pressing = false
        @panning = nil
        controller.cancel
      end
      state.on(:hover_leave) { |_event| @hover = nil }
      # A release that happens after focus moved never arrives.
      state.on(:blur) { |_event| @space_held = false }
    end

    private def wheel(x : Float32, y : Float32, delta_y : Float32) : Tuple(Float32, Float32)
      return {0_f32, 0_f32} if delta_y == 0
      lx, ly = x - @origin[0], y - @origin[1]
      delta_y < 0 ? viewport.zoom_in(lx, ly) : viewport.zoom_out(lx, ly)
      {0_f32, delta_y}
    end

    private def paint(canvas : G::Recorder, width : Float32, height : Float32) : Nil
      @view_width, @view_height = width.to_f, height.to_f
      unless @fitted
        viewport.fit(document.width, document.height, @view_width, @view_height)
        @fitted = true
      end
      fill(canvas, 0.0, 0.0, @view_width, @view_height, background)
      visible = viewport.visible_rect(@view_width, @view_height)
      tiles.sync(visible)
      ix, iy, iw, ih = image_rect
      draw_checkerboard(canvas, ix, iy, iw, ih) if show_checkerboard?
      sampler = G::Sampler.new(viewport.nearest? ? G::Filter::Nearest : G::Filter::Linear)
      # Only the visible part of the document texture, so huge documents
      # zoomed in keep small view coordinates.
      shown = visible.intersect(document.bounds)
      unless shown.empty?
        region = G::TextureRegion.new(tiles.texture.texture, shown.x, shown.y, shown.width, shown.height)
        sx, sy = viewport.to_view(shown.x.to_f, shown.y.to_f)
        canvas.save do
          canvas.translate(sx, sy)
          canvas.scale(shown.width * viewport.zoom, shown.height * viewport.zoom)
          canvas.draw_mesh(G::Drawing::QUAD, G::Material.new(region, sampler))
        end
      end
      if show_grid?
        Overlay.grid(viewport, document.width, document.height, @view_width, @view_height).each do |segment|
          line(canvas, segment, 1.0, grid_color)
        end
      end
      selection_overlay.each { |segment| line(canvas, segment, 1.0, segment.dark ? ants_dark : ants_light) }
      cursor_overlay.each { |segment| line(canvas, segment, 1.0, segment.dark ? ants_dark : ants_light) }
    end

    # Marching ants around the selection and any selection being dragged.
    def selection_overlay : Array(Overlay::Segment)
      revision = document.selection.mask.revision
      unless revision == @outline_revision
        @outline = document.selection.outline
        @outline_revision = revision
      end
      edges = @outline.dup
      if rect = controller.drag_rect
        unless rect.empty?
          edges.concat([{rect.x, rect.y, rect.right, rect.y}, {rect.right, rect.y, rect.right, rect.bottom},
                        {rect.x, rect.bottom, rect.right, rect.bottom}, {rect.x, rect.y, rect.x, rect.bottom}])
        end
      end
      segments = Overlay.ants(edges, viewport, ants_phase)
      lasso = controller.lasso
      lasso.each_cons_pair do |a, b|
        ax, ay = viewport.to_view(a[0], a[1])
        bx, by = viewport.to_view(b[0], b[1])
        segments << Overlay::Segment.new(ax, ay, bx, by)
      end
      segments
    end

    # The brush outline under the pointer, light around dark: the footprint
    # at the live pen pressure while pressing, at full pressure (the
    # largest dab) while hovering.
    def cursor_overlay : Array(Overlay::Segment)
      position = hover || return [] of Overlay::Segment
      brush = controller.active_brush || return [] of Overlay::Segment
      pressure = @pressing && !@panning ? pen.pressure : 1.0
      points = Overlay.brush_outline(brush, position[0], position[1], viewport, pressure)
      segments = [] of Overlay::Segment
      points.each_with_index do |point, index|
        following = points[(index + 1) % points.size]
        segments << Overlay::Segment.new(point[0], point[1], following[0], following[1], index.even?)
      end
      segments
    end

    private def draw_checkerboard(canvas : G::Recorder, x : Float64, y : Float64, width : Float64, height : Float64) : Nil
      cell = 8.0
      columns = {(width / cell).ceil.to_i, 1}.max
      rows = {(height / cell).ceil.to_i, 1}.max
      texture = checker_texture(columns, rows)
      canvas.save do
        canvas.translate(x, y)
        canvas.scale(columns * cell, rows * cell)
        canvas.draw_mesh(G::Drawing::QUAD, G::Material.new(G::TextureRegion.new(texture), G::Sampler.new(G::Filter::Nearest)))
      end
    end

    # One texel per checker cell, rebuilt only when the cell count changes.
    private def checker_texture(columns : Int32, rows : Int32) : G::Texture
      if (texture = @checker) && @checker_size == {columns, rows}
        return texture
      end
      light = Raster::RGBA.from_color(checker_light)
      dark = Raster::RGBA.from_color(checker_dark)
      pixels = Bytes.new(columns * rows * 4)
      (columns * rows).times do |index|
        color = ((index % columns) + (index // columns)).even? ? light : dark
        pixels[index * 4] = Raster.to_byte(color.r)
        pixels[index * 4 + 1] = Raster.to_byte(color.g)
        pixels[index * 4 + 2] = Raster.to_byte(color.b)
        pixels[index * 4 + 3] = 255_u8
      end
      @checker_size = {columns, rows}
      @checker = G::Texture.new(G::Image.new(columns, rows, pixels))
    end

    private def line(canvas : G::Recorder, segment : Overlay::Segment, thickness : Float64, color : Garnet::Color) : Nil
      length = segment.length
      return if length <= 0
      canvas.save do
        canvas.translate(segment.x0, segment.y0)
        canvas.rotate(::Math.atan2(segment.y1 - segment.y0, segment.x1 - segment.x0))
        canvas.translate(0.0, -thickness / 2)
        canvas.scale(length, thickness)
        canvas.draw_mesh(G::Drawing::QUAD, G::Material.new(G::TextureRegion.new(G::Drawing.white), tint: color))
      end
    end

    private def fill(canvas : G::Recorder, x : Float64, y : Float64, width : Float64, height : Float64, color : Garnet::Color) : Nil
      return if width <= 0 || height <= 0
      canvas.save do
        canvas.translate(x, y)
        canvas.scale(width, height)
        canvas.draw_mesh(G::Drawing::QUAD, G::Material.new(G::TextureRegion.new(G::Drawing.white), tint: color))
      end
    end
  end
end

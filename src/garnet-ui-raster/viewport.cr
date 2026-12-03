module Garnet::UIRaster
  # Maps image pixels to view units: `view = image * zoom + pan`.
  #
  # Headless, so zoom and pan logic is testable without a window.
  class Viewport
    # Zoom steps `#zoom_in` and `#zoom_out` move through.
    STEPS    = [1.0 / 16, 1.0 / 8, 1.0 / 4, 1.0 / 3, 1.0 / 2, 2.0 / 3, 1.0, 1.5, 2.0, 3.0, 4.0, 6.0, 8.0, 12.0, 16.0, 24.0, 32.0, 48.0, 64.0]
    MIN_ZOOM = STEPS.first
    MAX_ZOOM = STEPS.last

    getter zoom : Float64 = 1.0
    property pan_x : Float64 = 0.0
    property pan_y : Float64 = 0.0
    # Snaps zoom to whole multiples at 1× and above, for pixel art.
    property? pixel_snap : Bool = false
    # The zoom from which the pixel grid shows.
    property grid_zoom : Float64 = 8.0
    # Advances on every change, for pull-based redraws.
    getter revision = 0_u64

    def zoom=(value : Float64) : Nil
      value = value.clamp(MIN_ZOOM, MAX_ZOOM)
      value = value.round if pixel_snap? && value >= 1.0
      return if value == @zoom
      @zoom = value
      @revision += 1
    end

    def to_view(x : Float64, y : Float64) : Tuple(Float64, Float64)
      {x * zoom + pan_x, y * zoom + pan_y}
    end

    def to_image(x : Float64, y : Float64) : Tuple(Float64, Float64)
      {(x - pan_x) / zoom, (y - pan_y) / zoom}
    end

    # Scrolls by a view-unit delta.
    def pan_by(dx : Float64, dy : Float64) : Nil
      return if dx == 0 && dy == 0
      @pan_x += dx
      @pan_y += dy
      @revision += 1
    end

    # Zooms to *value*, keeping the image point under view (*x*, *y*) fixed.
    def zoom_at(x : Float64, y : Float64, value : Float64) : Nil
      image_x, image_y = to_image(x, y)
      self.zoom = value
      @pan_x = x - image_x * zoom
      @pan_y = y - image_y * zoom
      @revision += 1
    end

    def zoom_in(x : Float64, y : Float64) : Nil
      zoom_at(x, y, STEPS.find { |step| step > zoom + 1e-9 } || MAX_ZOOM)
    end

    def zoom_out(x : Float64, y : Float64) : Nil
      zoom_at(x, y, STEPS.reverse.find { |step| step < zoom - 1e-9 } || MIN_ZOOM)
    end

    # Centers a *width* × *height* image in the view, as large as fits
    # within *padding*; with pixel snap, rounded down to a whole zoom.
    def fit(width : Int32, height : Int32, view_width : Float64, view_height : Float64, padding : Float64 = 16.0) : Nil
      available_w = {view_width - padding * 2, 1.0}.max
      available_h = {view_height - padding * 2, 1.0}.max
      value = {available_w / width, available_h / height}.min
      value = value.floor if pixel_snap? && value >= 1.0
      self.zoom = value
      @pan_x = ((view_width - width * zoom) / 2).round
      @pan_y = ((view_height - height * zoom) / 2).round
      @revision += 1
    end

    # Whether magnified pixels draw as hard squares (nearest sampling).
    def nearest? : Bool
      zoom >= 2.0
    end

    def grid_visible? : Bool
      zoom >= grid_zoom
    end

    # The image pixels visible in a view of the given size.
    def visible_rect(view_width : Float64, view_height : Float64) : Raster::Rect
      x0, y0 = to_image(0.0, 0.0)
      x1, y1 = to_image(view_width, view_height)
      Raster::Rect.from_bounds(x0.floor.to_i, y0.floor.to_i, x1.ceil.to_i, y1.ceil.to_i)
    end
  end
end

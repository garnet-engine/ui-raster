module Garnet::UIRaster
  # Overlay geometry in view units: the brush cursor, marching ants and the
  # pixel grid. Headless, so it is tested without drawing.
  module Overlay
    # A line segment; *dark* picks the darker of the two overlay colors.
    record Segment, x0 : Float64, y0 : Float64, x1 : Float64, y1 : Float64, dark : Bool = true do
      def length : Float64
        ::Math.sqrt((x1 - x0) ** 2 + (y1 - y0) ** 2)
      end
    end

    # A closed outline of the brush footprint around image point (*x*, *y*):
    # the pixel under the cursor for pixel-perfect brushes, else an
    # ellipse of the brush's diameter, roundness and angle.
    def self.brush_outline(brush : Raster::Brush, x : Float64, y : Float64, viewport : Viewport,
                           pressure : Float64 = 1.0) : Array(Tuple(Float64, Float64))
      if brush.pixel_perfect?
        px, py = x.floor, y.floor
        return [{px, py}, {px + 1, py}, {px + 1, py + 1}, {px, py + 1}].map { |(cx, cy)| viewport.to_view(cx, cy) }
      end
      diameter = brush.size * (brush.size_pressure.try(&.evaluate(pressure)) || 1.0)
      radius_x = diameter / 2.0
      radius_y = radius_x * brush.roundness
      angle = brush.angle * ::Math::PI / 180.0
      steps = (radius_x * viewport.zoom).clamp(12.0, 96.0).to_i
      (0...steps).map do |step|
        t = step * 2.0 * ::Math::PI / steps
        ox, oy = radius_x * ::Math.cos(t), radius_y * ::Math.sin(t)
        viewport.to_view(x + ox * ::Math.cos(angle) - oy * ::Math.sin(angle), y + ox * ::Math.sin(angle) + oy * ::Math.cos(angle))
      end
    end

    # Dashes along selection edges (image units, from
    # `Raster::Selection#outline`) in view units, alternating dark and
    # light. Advancing *phase* (view units) makes the ants march.
    def self.ants(edges : Array(Tuple(Int32, Int32, Int32, Int32)), viewport : Viewport, phase : Float64,
                  dash : Float64 = 4.0) : Array(Segment)
      result = [] of Segment
      edges.each do |x0, y0, x1, y1|
        ax, ay = viewport.to_view(x0.to_f, y0.to_f)
        bx, by = viewport.to_view(x1.to_f, y1.to_f)
        length = ::Math.sqrt((bx - ax) ** 2 + (by - ay) ** 2)
        next if length <= 0
        # Dash parity follows the view position so neighboring edges line up.
        start = -((ax + ay + phase) % (dash * 2))
        position = start
        while position < length
          from = {position, 0.0}.max
          to = {position + dash, length}.min
          if to > from
            dark = (((position - start) / dash).round.to_i).even?
            result << Segment.new(ax + (bx - ax) * from / length, ay + (by - ay) * from / length,
              ax + (bx - ax) * to / length, ay + (by - ay) * to / length, dark)
          end
          position += dash
        end
      end
      result
    end

    # Pixel boundary lines over the visible part of a *width* × *height*
    # image, or nothing below the viewport's grid zoom.
    def self.grid(viewport : Viewport, width : Int32, height : Int32, view_width : Float64, view_height : Float64) : Array(Segment)
      return [] of Segment unless viewport.grid_visible?
      visible = viewport.visible_rect(view_width, view_height).intersect(Raster::Rect.new(0, 0, width, height))
      return [] of Segment if visible.empty?
      lines = [] of Segment
      top = viewport.to_view(0.0, visible.y.to_f)[1]
      bottom = viewport.to_view(0.0, visible.bottom.to_f)[1]
      left = viewport.to_view(visible.x.to_f, 0.0)[0]
      right = viewport.to_view(visible.right.to_f, 0.0)[0]
      (visible.x..visible.right).each do |x|
        vx = viewport.to_view(x.to_f, 0.0)[0]
        lines << Segment.new(vx, top, vx, bottom)
      end
      (visible.y..visible.bottom).each do |y|
        vy = viewport.to_view(0.0, y.to_f)[1]
        lines << Segment.new(left, vy, right, vy)
      end
      lines
    end
  end
end

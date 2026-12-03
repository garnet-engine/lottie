module Garnet::Lottie
  # Evaluates Lottie Gradient Fill (`gf`) and Gradient Stroke (`gs`) paints
  # into `Graphics::LinearGradient`, `Graphics::RadialGradient` or
  # `Graphics::TwoCircleGradient` with animated stops and opacity tracks.
  private class GradientPaint
    @type : Int32
    @start_point : Property
    @end_point : Property
    @stop_count : Int32
    @stops_property : VariableProperty
    @opacity : Property
    @highlight_length : Property?
    @highlight_angle : Property?
    @width : Property?
    @dashes = [] of Property
    @dash_offset : Property?
    @style : Vector::Stroke
    @rule : Vector::FillRule
    @blend : Graphics::BlendMode

    def initialize(paint : Input, fps : Float64)
      paint.only("ty t s e g o h a r w lc lj ml nm mn ix hd bm d")
      @blend = Blend.parse(paint.optional("bm"))
      grad_type = paint["t"].integer
      paint["t"].fail("gradient type must be 1 (linear) or 2 (radial)") unless grad_type == 1 || grad_type == 2
      @type = grad_type
      @start_point = Property.new(paint["s"], 2, fps)
      @end_point = Property.new(paint["e"], 2, fps)
      grad_colors = paint["g"]
      grad_colors.only("p k")
      @stop_count = grad_colors["p"].integer
      grad_colors["p"].fail("gradient must have at least one color stop") unless @stop_count >= 1
      @stops_property = VariableProperty.new(grad_colors["k"], fps, min_count: @stop_count * 4)
      @opacity = Property.new(paint["o"], 1, fps)
      @highlight_length = paint.optional("h").try { |prop| Property.new(prop, 1, fps) }
      @highlight_angle = paint.optional("a").try { |prop| Property.new(prop, 1, fps) }
      @width = paint["ty"].string == "gs" ? Property.new(paint["w"], 1, fps) : nil
      parse_dashes(paint, fps)
      @style = parse_stroke_style(paint)
      rule = paint.optional("r").try(&.number) || 1.0
      paint.fail("invalid fill rule") unless rule == 1 || rule == 2
      @rule = rule == 2 ? Vector::FillRule::EvenOdd : Vector::FillRule::NonZero
    end

    def draw(paths : Array(Vector::Path), time : Time::Span) : Graphics::Drawing
      return Graphics::Drawing.new([] of Graphics::DrawingOp) if paths.empty?
      combined = Vector::Path.new(paths.flat_map(&.commands))
      return Graphics::Drawing.new([] of Graphics::DrawingOp) if combined.commands.empty?

      start_pt = @start_point.sample(time)
      end_pt = @end_point.sample(time)
      opacity = (@opacity.sample(time)[0] / 100.0).clamp(0.0, 1.0)
      stops = build_stops(@stops_property.sample(time), opacity)
      paint = build_paint(start_pt, end_pt, stops, time)
      width = @width.try(&.sample(time)[0])

      drawing = Graphics::Drawing.record do |canvas|
        if width
          if width > 0
            dashes = @dashes.map { |prop| prop.sample(time)[0] }
            dashes.clear if dashes.any? { |len| len < 0 }
            offset = @dash_offset.try(&.sample(time)[0]) || 0.0
            stroke = Vector::Stroke.new(width, @style.cap, @style.join, @style.miter_limit, dashes: dashes, dash_offset: offset)
            canvas.stroke(combined, paint, stroke)
          end
        else
          canvas.fill(combined, paint, @rule)
        end
      end
      Blend.wrap(drawing, @blend)
    end

    private def build_paint(start_pt : Array(Float64), end_pt : Array(Float64),
                            stops : Array(Graphics::GradientStop), time : Time::Span) : Garnet::Color | Graphics::Gradient
      sx, sy = start_pt[0], start_pt[1]
      ex, ey = end_pt[0], end_pt[1]
      if @type == 1
        return stops.first.color if (sx - ex).abs <= 1e-6 && (sy - ey).abs <= 1e-6
        Graphics::LinearGradient.new(sx, sy, ex, ey, stops)
      else
        radius = ::Math.hypot(ex - sx, ey - sy)
        return stops.first.color if radius <= 1e-6
        hl_len = @highlight_length.try(&.sample(time)[0]) || 0.0
        if hl_len.abs > 1e-4
          hl_ang = (@highlight_angle.try(&.sample(time)[0]) || 0.0) * ::Math::PI / 180.0
          base_ang = ::Math.atan2(ey - sy, ex - sx)
          dist = radius * (hl_len / 100.0).clamp(-0.99, 0.99)
          fx = sx + ::Math.cos(base_ang + hl_ang) * dist
          fy = sy + ::Math.sin(base_ang + hl_ang) * dist
          Graphics::TwoCircleGradient.new(fx, fy, 0.0, sx, sy, radius, stops)
        else
          Graphics::RadialGradient.new(sx, sy, radius, stops)
        end
      end
    end

    private def build_stops(raw : Array(Float64), layer_opacity : Float64) : Array(Graphics::GradientStop)
      color_count = @stop_count
      rgb_stops = Array(Tuple(Float64, Float64, Float64, Float64)).new(color_count) do |idx|
        base = idx * 4
        {raw[base].clamp(0.0, 1.0), raw[base + 1], raw[base + 2], raw[base + 3]}
      end
      alpha_start = color_count * 4
      alpha_stops = parse_alpha_stops(raw, alpha_start)

      offsets = rgb_stops.map(&.[0])
      alpha_stops.each { |pair| offsets << pair[0] }
      offsets.sort!
      unique = [] of Float64
      offsets.each { |off| unique << off if unique.empty? || (off - unique.last).abs > 1e-6 }

      unique.map do |off|
        red, green, blue = sample_rgb(rgb_stops, off)
        alpha = sample_alpha(alpha_stops, off) * layer_opacity
        color = Garnet::Color.new(
          Blend.srgb_to_linear(red),
          Blend.srgb_to_linear(green),
          Blend.srgb_to_linear(blue),
          alpha.clamp(0.0, 1.0).to_f32
        )
        Graphics::GradientStop.new(off.to_f32, color)
      end
    end

    private def parse_alpha_stops(raw : Array(Float64), start_index : Int32) : Array(Tuple(Float64, Float64))
      remaining = raw.size - start_index
      return [] of Tuple(Float64, Float64) if remaining < 2
      pair_count = remaining // 2
      Array(Tuple(Float64, Float64)).new(pair_count) do |idx|
        base = start_index + idx * 2
        {raw[base].clamp(0.0, 1.0), raw[base + 1].clamp(0.0, 1.0)}
      end
    end

    private def sample_rgb(stops : Array(Tuple(Float64, Float64, Float64, Float64)),
                           offset : Float64) : Tuple(Float64, Float64, Float64)
      return {stops.first[1], stops.first[2], stops.first[3]} if offset <= stops.first[0]
      return {stops.last[1], stops.last[2], stops.last[3]} if offset >= stops.last[0]
      (0...(stops.size - 1)).each do |idx|
        left = stops[idx]
        right = stops[idx + 1]
        next unless offset <= right[0]
        span = right[0] - left[0]
        weight = span > 1e-9 ? (offset - left[0]) / span : 0.0
        return {
          left[1] + (right[1] - left[1]) * weight,
          left[2] + (right[2] - left[2]) * weight,
          left[3] + (right[3] - left[3]) * weight,
        }
      end
      {stops.last[1], stops.last[2], stops.last[3]}
    end

    private def sample_alpha(stops : Array(Tuple(Float64, Float64)), offset : Float64) : Float64
      return 1.0 if stops.empty?
      return stops.first[1] if offset <= stops.first[0]
      return stops.last[1] if offset >= stops.last[0]
      (0...(stops.size - 1)).each do |idx|
        left = stops[idx]
        right = stops[idx + 1]
        next unless offset <= right[0]
        span = right[0] - left[0]
        weight = span > 1e-9 ? (offset - left[0]) / span : 0.0
        return left[1] + (right[1] - left[1]) * weight
      end
      stops.last[1]
    end

    private def parse_dashes(paint : Input, fps : Float64) : Nil
      return unless pattern = paint.optional("d")
      pattern.fail("dash patterns require a stroke") unless @width
      entries = pattern.array
      entries.each_with_index do |entry, index|
        entry.only("n v nm")
        name = entry["n"].string
        if name == "o"
          entry.fail("dash offset must occur once at the end") if @dash_offset || index != entries.size - 1
          @dash_offset = Property.new(entry["v"], 1, fps)
        else
          expected = @dashes.size.even? ? "d" : "g"
          entry["n"].fail("expected alternating dash/gap entries beginning with dash") unless name == expected
          @dashes << Property.new(entry["v"], 1, fps)
        end
      end
    end

    private def parse_stroke_style(paint : Input) : Vector::Stroke
      cap = (paint.optional("lc").try(&.number) || 1).to_i
      join = (paint.optional("lj").try(&.number) || 1).to_i
      paint.fail("invalid stroke cap/join") unless (1..3).includes?(cap) && (1..3).includes?(join)
      Vector::Stroke.new(
        cap: Vector::LineCap.from_value(cap - 1),
        join: Vector::LineJoin.from_value(join - 1),
        miter_limit: paint.optional("ml").try(&.number) || 4.0
      )
    end
  end
end

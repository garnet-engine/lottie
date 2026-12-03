module Garnet::Lottie
  private class Transform
    @anchor : Property
    @position : Position
    @scale : Property
    @rotation : Property
    @opacity : Property
    @skew : Property?
    @skew_axis : Property?

    def initialize(input : Input?, fps : Float64)
      input.try(&.only("a p s r o sk sa nm mn ty ix hd"))
      @anchor = property(input, "a", "[0,0]", 2, fps)
      @position = Position.new(input.try(&.optional("p")), fps)
      @scale = property(input, "s", "[100,100]", 2, fps)
      @rotation = property(input, "r", "0", 1, fps)
      @opacity = property(input, "o", "100", 1, fps)
      @skew = input.try(&.optional("sk")).try { |prop| Property.new(prop, 1, fps) }
      @skew_axis = input.try(&.optional("sa")).try { |prop| Property.new(prop, 1, fps) }
    end

    private def property(input, key, fallback, count, fps)
      Property.new(input.try(&.optional(key)) || Input.new(JSON.parse(%({"k":#{fallback}}))), count, fps, key == "s" ? 100.0 : 0.0)
    end

    def matrix(time : Time::Span) : Garnet::Math::Mat4
      anchor = @anchor.sample(time)
      pos = @position.sample(time)
      scale = @scale.sample(time)
      rot = (@rotation.sample(time)[0] * ::Math::PI / 180.0).to_f32
      mat = Garnet::Math::Mat4.identity.translate(pos[0].to_f32, pos[1].to_f32).rotate_z(rot)
      if skew_prop = @skew
        sk = skew_prop.sample(time)[0]
        if sk.abs > 1e-6
          sa = @skew_axis.try(&.sample(time)[0]) || 0.0
          mat = mat * skew_matrix(sk, sa)
        end
      end
      mat.scale((scale[0] / 100.0).to_f32, (scale[1] / 100.0).to_f32)
        .translate(-anchor[0].to_f32, -anchor[1].to_f32)
    end

    def opacity(time : Time::Span) : Float32
      (@opacity.sample(time)[0] / 100.0).clamp(0.0, 1.0).to_f32
    end

    private def skew_matrix(skew_deg : Float64, axis_deg : Float64) : Garnet::Math::Mat4
      sk_rad = -skew_deg.clamp(-85.0, 85.0) * ::Math::PI / 180.0
      sa_rad = (axis_deg * ::Math::PI / 180.0).to_f32
      tan_k = ::Math.tan(sk_rad).to_f32
      shear = Garnet::Math::Mat4.new { |idx| idx == 4 ? tan_k : (idx % 5 == 0 ? 1_f32 : 0_f32) }
      if sa_rad.abs > 1e-6
        Garnet::Math::Mat4.identity.rotate_z(sa_rad) * shear * Garnet::Math::Mat4.identity.rotate_z(-sa_rad)
      else
        shear
      end
    end
  end

  private class Geometry
    @type : String
    @direction : Int32
    @position : Property?
    @size : Property?
    @radius : Property?
    @path_property : PathProperty?
    # Polystar (`sr`) fields
    @star_type : Int32 = 1
    @points : Property?
    @rotation : Property?
    @outer_radius : Property?
    @outer_round : Property?
    @inner_radius : Property?
    @inner_round : Property?

    @last : Array(Float64)? = nil
    @result : Vector::Path? = nil

    def initialize(input : Input, fps : Float64)
      @type = input["ty"].string
      direction = (input.optional("d").try(&.number) || 1.0).to_i
      input.fail("unsupported shape direction #{direction}") unless direction == 1 || direction == 2 || direction == 3
      @direction = direction
      case @type
      when "sh"
        input.only("ty ks d nm mn ix hd ind")
        @path_property = PathProperty.new(input["ks"], fps)
      when "rc"
        input.only("ty p s r d nm mn ix hd")
        @position = Property.new(input["p"], 2, fps)
        @size = Property.new(input["s"], 2, fps)
        @radius = Property.new(input["r"], 1, fps)
      when "el"
        input.only("ty p s d nm mn ix hd")
        @position = Property.new(input["p"], 2, fps)
        @size = Property.new(input["s"], 2, fps)
      when "sr"
        input.only("ty sy pt p r or os ir is d nm mn ix hd")
        @star_type = input["sy"].integer
        input["sy"].fail("polystar type must be 1 (star) or 2 (polygon)") unless @star_type == 1 || @star_type == 2
        @points = Property.new(input["pt"], 1, fps)
        @position = Property.new(input["p"], 2, fps)
        @rotation = Property.new(input["r"], 1, fps)
        @outer_radius = Property.new(input["or"], 1, fps)
        @outer_round = Property.new(input["os"], 1, fps)
        if @star_type == 1
          @inner_radius = Property.new(input["ir"], 1, fps)
          @inner_round = Property.new(input["is"], 1, fps)
        end
      else
        input["ty"].fail("unsupported geometry type #{@type}")
      end
    end

    def path(time : Time::Span) : Vector::Path
      if property = @path_property
        sampled = property.sample(time)
        return @direction == 3 ? PathModifiers.reverse_path(sampled) : sampled
      end
      return polystar_path(time) if @type == "sr"
      rect_or_ellipse_path(time)
    end

    private def rect_or_ellipse_path(time : Time::Span) : Vector::Path
      pos = (@position || raise ParseError.new("missing shape position")).sample(time)
      size = (@size || raise ParseError.new("missing shape size")).sample(time)
      rad = @radius.try(&.sample(time)[0]) || 0.0
      key = pos + size + [rad]
      if (cached = @result) && @last == key
        return cached
      end
      @last = key
      raise ParseError.new("negative shape dimensions") if size.any? { |val| val < 0 } || rad < 0
      built = if @type == "rc"
                Vector::Path.round_rect(pos[0] - size[0] / 2, pos[1] - size[1] / 2, size[0], size[1], {rad, size[0] / 2, size[1] / 2}.min)
              else
                Vector::Path.build do |builder|
                  builder.ellipse(pos[0], pos[1], size[0] / 2, size[1] / 2, 0, 0, 2 * ::Math::PI)
                  builder.close
                end
              end
      @result = @direction == 3 ? PathModifiers.reverse_path(built) : built
    end

    private def polystar_path(time : Time::Span) : Vector::Path
      pts = (@points || raise ParseError.new("missing polystar points")).sample(time)[0]
      pos = (@position || raise ParseError.new("missing polystar position")).sample(time)
      rot = (@rotation || raise ParseError.new("missing polystar rotation")).sample(time)[0]
      outer_r = (@outer_radius || raise ParseError.new("missing polystar outer radius")).sample(time)[0]
      outer_rd = (@outer_round || raise ParseError.new("missing polystar outer roundness")).sample(time)[0]
      inner_r = @inner_radius.try(&.sample(time)[0]) || 0.0
      inner_rd = @inner_round.try(&.sample(time)[0]) || 0.0
      key = [pts, pos[0], pos[1], rot, outer_r, outer_rd, inner_r, inner_rd]
      if (cached = @result) && @last == key
        return cached
      end
      @last = key
      @result = PathModifiers.polystar(@star_type, pts, pos[0], pos[1], rot, outer_r, outer_rd, inner_r, inner_rd, @direction)
    end
  end

  private class SolidPaint
    @color : Property
    @opacity : Property
    @width : Property?
    @dashes = [] of Property
    @dash_offset : Property?
    @style : Vector::Stroke
    @rule : Vector::FillRule
    @blend : Graphics::BlendMode
    @last : Array(Array(Float64))? = nil
    @last_paths : Array(Vector::Path)? = nil
    @result : Graphics::Drawing? = nil

    def initialize(paint : Input, fps : Float64)
      paint.only("ty c o r w lc lj ml nm mn ix hd bm d")
      @blend = Blend.parse(paint.optional("bm"))
      @color = Property.new(paint["c"], 4, fps)
      @opacity = Property.new(paint["o"], 1, fps)
      @width = paint["ty"].string == "st" ? Property.new(paint["w"], 1, fps) : nil
      parse_dashes(paint, fps)
      cap = (paint.optional("lc").try(&.number) || 1).to_i
      join = (paint.optional("lj").try(&.number) || 1).to_i
      paint.fail("invalid stroke cap/join") unless (1..3).includes?(cap) && (1..3).includes?(join)
      @style = Vector::Stroke.new(
        cap: Vector::LineCap.from_value(cap - 1),
        join: Vector::LineJoin.from_value(join - 1),
        miter_limit: paint.optional("ml").try(&.number) || 4.0
      )
      rule = paint.optional("r").try(&.number) || 1.0
      paint.fail("invalid fill rule") unless rule == 1 || rule == 2
      @rule = rule == 2 ? Vector::FillRule::EvenOdd : Vector::FillRule::NonZero
    end

    def draw(paths : Array(Vector::Path), time : Time::Span) : Graphics::Drawing
      color = @color.sample(time)
      opacity = @opacity.sample(time)[0]
      width = @width.try(&.sample(time)[0])
      dashes = @dashes.map { |prop| prop.sample(time)[0] }
      offset = @dash_offset.try(&.sample(time)[0]) || 0.0
      dashes.clear if dashes.any? { |len| len < 0 }
      signature = [color, [opacity, width || -1.0, offset], dashes]
      if (cached = @result) && @last == signature && @last_paths == paths
        return cached
      end
      @last = signature
      @last_paths = paths
      rgba = Garnet::Color.new(
        Blend.srgb_to_linear(color[0]),
        Blend.srgb_to_linear(color[1]),
        Blend.srgb_to_linear(color[2]),
        (color[3] * opacity / 100.0).clamp(0.0, 1.0).to_f32
      )
      combined = Vector::Path.new(paths.flat_map(&.commands))
      drawing = Graphics::Drawing.record do |canvas|
        if width
          if width > 0
            stroke = Vector::Stroke.new(width, @style.cap, @style.join, @style.miter_limit, dashes: dashes, dash_offset: offset)
            canvas.stroke(combined, rgba, stroke)
          end
        else
          canvas.fill(combined, rgba, @rule)
        end
      end
      @result = Blend.wrap(drawing, @blend)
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
  end

  private class TrimModifier
    @start : Property
    @end : Property
    @offset : Property
    @simultaneously : Bool

    def initialize(input : Input, fps : Float64)
      input.only("ty s e o m nm mn ix hd")
      @start = Property.new(input["s"], 1, fps)
      @end = Property.new(input["e"], 1, fps)
      @offset = Property.new(input["o"], 1, fps)
      mode = input.optional("m").try(&.integer) || 1
      input["m"].fail("trim mode must be 1 or 2") unless mode == 1 || mode == 2
      @simultaneously = mode == 1
    end

    def apply(paths : Array(Vector::Path), time : Time::Span) : Array(Vector::Path)
      PathModifiers.trim_paths(paths, @start.sample(time)[0], @end.sample(time)[0], @offset.sample(time)[0], @simultaneously)
    end
  end

  private class RoundModifier
    @radius : Property

    def initialize(input : Input, fps : Float64)
      input.only("ty r nm mn ix hd")
      @radius = Property.new(input["r"], 1, fps)
    end

    def apply(paths : Array(Vector::Path), time : Time::Span) : Array(Vector::Path)
      radius = @radius.sample(time)[0]
      return paths if radius <= 1e-6
      paths.map { |path| PathModifiers.round_corners(path, radius) }
    end
  end

  private class MergeModifier
    @mode : Int32

    def initialize(input : Input)
      input.only("ty mm nm mn ix hd")
      mode = input.optional("mm").try(&.integer) || 1
      input.fail("merge paths mode must be 1..5") unless (1..5).includes?(mode)
      @mode = mode
    end

    def apply(paths : Array(Vector::Path), _time : Time::Span) : Array(Vector::Path)
      PathModifiers.merge_paths(paths, @mode)
    end
  end

  private class Repeater
    @copies : Property
    @offset : Property
    @composite : Int32
    @anchor : Property
    @position : Position
    @scale : Property
    @rotation : Property
    @start_opacity : Property
    @end_opacity : Property

    def initialize(input : Input, fps : Float64)
      input.only("ty c o m tr nm mn ix hd")
      @copies = Property.new(input["c"], 1, fps)
      @offset = Property.new(input["o"], 1, fps)
      @composite = input.optional("m").try(&.integer) || 1
      tr = input["tr"]
      tr.only("ty a p s r so eo nm mn ix hd")
      @anchor = prop(tr, "a", "[0,0]", 2, fps)
      @position = Position.new(tr.optional("p"), fps)
      @scale = prop(tr, "s", "[100,100]", 2, fps)
      @rotation = prop(tr, "r", "0", 1, fps)
      @start_opacity = prop(tr, "so", "100", 1, fps)
      @end_opacity = prop(tr, "eo", "100", 1, fps)
    end

    private def prop(input : Input, key : String, fallback : String, count : Int32, fps : Float64) : Property
      Property.new(input.optional(key) || Input.new(JSON.parse(%({"k":#{fallback}}))), count, fps, key == "s" ? 100.0 : 0.0)
    end

    def apply(content : Graphics::Drawing, time : Time::Span) : Graphics::Drawing
      copies = @copies.sample(time)[0].ceil.to_i
      return Graphics::Drawing.new([] of Graphics::DrawingOp) if copies <= 0
      offset = @offset.sample(time)[0]
      anchor = @anchor.sample(time)
      pos = @position.sample(time)
      scale = @scale.sample(time)
      rot = @rotation.sample(time)[0] * ::Math::PI / 180.0
      so = (@start_opacity.sample(time)[0] / 100.0).clamp(0.0, 1.0)
      eo = (@end_opacity.sample(time)[0] / 100.0).clamp(0.0, 1.0)

      ops = [] of Graphics::DrawingOp
      indices = @composite == 2 ? (0...copies).to_a : (0...copies).to_a.reverse
      indices.each do |idx|
        step = idx + offset
        sx = ((scale[0] / 100.0) ** step).to_f32
        sy = ((scale[1] / 100.0) ** step).to_f32
        mat = Garnet::Math::Mat4.identity
          .translate((pos[0] * step).to_f32, (pos[1] * step).to_f32)
          .rotate_z((rot * step).to_f32)
          .scale(sx, sy)
          .translate(-anchor[0].to_f32, -anchor[1].to_f32)
        t = copies > 1 ? idx.to_f64 / (copies - 1) : 0.0
        alpha = (so + (eo - so) * t).clamp(0.0, 1.0).to_f32
        next if alpha <= 0_f32
        layer_content = alpha == 1_f32 ? content : Graphics::Drawing.new([Graphics::LayerOp.new(content, alpha).as(Graphics::DrawingOp)])
        ops << Graphics::PictureOp.new(layer_content, mat)
      end
      Graphics::Drawing.new(ops)
    end
  end

  private alias PathModifier = TrimModifier | RoundModifier | MergeModifier
  private alias PaintItem = SolidPaint | GradientPaint
  private alias GroupEntry = Geometry | Group | PaintItem | PathModifier | Repeater

  private class Group
    @entries : Array(GroupEntry)
    @transform : Transform
    @blend : Graphics::BlendMode
    @last : Tuple(Graphics::Drawing, Garnet::Math::Mat4, Float32)? = nil
    @result : Graphics::Drawing? = nil
    @content : Graphics::Drawing? = nil
    @parts : Array(Graphics::Drawing)? = nil

    def initialize(items : Array(Input), fps : Float64, @blend : Graphics::BlendMode = Graphics::BlendMode::Normal)
      @entries = [] of GroupEntry
      @transform = Transform.new(nil, fps)
      items.each do |item|
        hidden = item.optional("hd").try(&.boolean) || false
        next if hidden
        parse_item(item, fps)
      end
    end

    private def parse_item(item : Input, fps : Float64) : Nil
      case item["ty"].string
      when "gr"
        item.only("ty it nm mn ix hd np cix bm")
        @entries << Group.new(item["it"].array, fps, Blend.parse(item.optional("bm")))
      when "tr"
        @transform = Transform.new(item, fps)
      when "sh", "rc", "el", "sr"
        @entries << Geometry.new(item, fps)
      when "fl", "st"
        @entries << SolidPaint.new(item, fps)
      when "gf", "gs"
        @entries << GradientPaint.new(item, fps)
      when "tm"
        @entries << TrimModifier.new(item, fps)
      when "rd"
        @entries << RoundModifier.new(item, fps)
      when "mm"
        @entries << MergeModifier.new(item)
      when "rp"
        @entries << Repeater.new(item, fps)
      else
        item["ty"].fail("unsupported shape type")
      end
    end

    # Collects this group's geometry paths transformed into its parent's space,
    # allowing outer-group paints and modifiers to style nested groups.
    def collect_paths(time : Time::Span) : Array(Vector::Path)
      paths = [] of Vector::Path
      modifiers = [] of PathModifier
      @entries.each do |entry|
        case entry
        when Geometry     then paths << entry.path(time)
        when Group        then paths.concat(entry.collect_paths(time))
        when PathModifier then modifiers << entry
        end
      end
      modifiers.each { |mod| paths = mod.apply(paths, time) }
      mat = @transform.matrix(time)
      return paths if mat == Garnet::Math::Mat4.identity
      paths.map { |path| transform_path(path, mat) }
    end

    def drawing(time : Time::Span) : Graphics::Drawing
      parts = render_parts(time)
      content = if (old = @content) && @parts == parts
                  old
                else
                  Graphics::Drawing.new(parts.map { |part| Graphics::PictureOp.new(part).as(Graphics::DrawingOp) })
                end
      @parts = parts
      @content = content
      matrix = @transform.matrix(time)
      opacity = @transform.opacity(time)
      key = {content, matrix, opacity}
      if (cached = @result) && @last == key
        return cached
      end
      @last = key
      moved = Graphics::Drawing.new([Graphics::PictureOp.new(content, matrix).as(Graphics::DrawingOp)])
      layered = opacity == 1 ? moved : Graphics::Drawing.new([Graphics::LayerOp.new(moved, opacity).as(Graphics::DrawingOp)])
      @result = Blend.wrap(layered, @blend)
    end

    private def render_parts(time : Time::Span) : Array(Graphics::Drawing)
      # Collect all group-level modifiers and index-scoped geometry pools.
      group_modifiers = @entries.compact_map { |entry| entry.as?(PathModifier) }
      repeaters = @entries.compact_map { |entry| entry.as?(Repeater) }

      # Renderable items (child groups & paints) draw back-to-front (reverse authoring order).
      renderables = [] of Tuple(Int32, Group | PaintItem)
      @entries.each_with_index do |entry, idx|
        case entry
        when Group, PaintItem
          renderables << {idx, entry}
        end
      end

      parts = [] of Graphics::Drawing
      renderables.reverse_each do |pair|
        idx, item = pair
        case item
        when Group
          parts << item.drawing(time)
        when PaintItem
          paths = paths_before(idx, group_modifiers, time)
          parts << item.draw(paths, time)
        end
      end

      return parts if repeaters.empty?
      combined = Graphics::Drawing.new(parts.map { |part| Graphics::PictureOp.new(part).as(Graphics::DrawingOp) })
      repeaters.each { |rep| combined = rep.apply(combined, time) }
      [combined]
    end

    private def paths_before(paint_index : Int32, modifiers : Array(PathModifier), time : Time::Span) : Array(Vector::Path)
      paths = [] of Vector::Path
      paint_index.times do |idx|
        entry = @entries[idx]
        case entry
        when Geometry then paths << entry.path(time)
        when Group    then paths.concat(entry.collect_paths(time))
        end
      end
      modifiers.each { |mod| paths = mod.apply(paths, time) }
      paths
    end

    private def transform_path(path : Vector::Path, mat : Garnet::Math::Mat4) : Vector::Path
      cmds = [] of Vector::Command
      path.commands.each do |cmd|
        case cmd.verb
        when .move?, .line?
          cmds << Vector::Command.new(cmd.verb, xform(mat, cmd.a))
        when .cubic?
          cmds << Vector::Command.new(cmd.verb, xform(mat, cmd.a), xform(mat, cmd.b), xform(mat, cmd.c))
        when .arc?
          # Flatten arcs when transformed by a non-identity matrix to preserve skew/non-uniform scale.
          return transform_flattened(path, mat)
        when .close?
          cmds << cmd
        end
      end
      Vector::Path.new(cmds)
    end

    private def transform_flattened(path : Vector::Path, mat : Garnet::Math::Mat4) : Vector::Path
      Vector::Path.build do |builder|
        path.contours(0.25).each do |pts|
          next if pts.size < 2
          closed = pts.size > 2 && (pts.first[0] - pts.last[0]).abs < 1e-6 && (pts.first[1] - pts.last[1]).abs < 1e-6
          verts = closed ? pts[0...-1] : pts
          first = xform(mat, verts[0])
          builder.move_to(first[0], first[1])
          (1...verts.size).each do |idx|
            pt = xform(mat, verts[idx])
            builder.line_to(pt[0], pt[1])
          end
          builder.close if closed
        end
      end
    end

    private def xform(mat : Garnet::Math::Mat4, pt : Vector::Point) : Vector::Point
      rx, ry = mat.transform(pt[0].to_f32, pt[1].to_f32)
      {rx.to_f64, ry.to_f64}
    end
  end

  private class Mask
    getter mode : String
    getter? inverted : Bool
    @path : PathProperty
    @opacity : Property

    def initialize(input : Input, fps : Float64)
      input.only("mode pt o inv x nm")
      @mode = input.optional("mode").try(&.string) || "a"
      @inverted = input.optional("inv").try(&.boolean) || false
      @path = PathProperty.new(input["pt"], fps)
      @opacity = if op = input.optional("o")
                   Property.new(op, 1, fps)
                 else
                   Property.new(Input.new(JSON.parse(%({"k":100}))), 1, fps)
                 end
    end

    def apply(content : Graphics::Drawing, time : Time::Span) : Graphics::Drawing
      return content if @mode == "n"
      alpha = (@opacity.sample(time)[0] / 100.0).clamp(0.0, 1.0).to_f32
      path = @path.sample(time)
      mask_drawing = Graphics::Drawing.record do |canvas|
        canvas.fill(path, Garnet::Color.new(1_f32, 1_f32, 1_f32, alpha))
      end
      invert = @mode == "s" ? !@inverted : @inverted
      Graphics::Drawing.new([Graphics::LayerOp.new(content, 1_f32, mask_drawing, Graphics::MaskMode::Alpha, inverted: invert).as(Graphics::DrawingOp)])
    end
  end
end

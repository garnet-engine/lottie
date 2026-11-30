module Garnet::Lottie
  private class Transform
    @anchor : Property
    @position : Position
    @scale : Property
    @rotation : Property
    @opacity : Property

    def initialize(input : Input?, fps : Float64)
      input.try(&.only("a p s r o nm mn ty ix hd"))
      @anchor = property(input, "a", "[0,0]", 2, fps)
      @position = Position.new(input.try(&.optional("p")), fps)
      @scale = property(input, "s", "[100,100]", 2, fps)
      @rotation = property(input, "r", "0", 1, fps)
      @opacity = property(input, "o", "100", 1, fps)
    end

    private def property(input, key, fallback, count, fps)
      Property.new(input.try(&.optional(key)) || Input.new(JSON.parse(%({"k":#{fallback}}))), count, fps, key == "s" ? 100.0 : 0.0)
    end

    def matrix(time : Time::Span) : Garnet::Math::Mat4
      a, p, s = @anchor.sample(time), @position.sample(time), @scale.sample(time)
      Garnet::Math::Mat4.identity.translate(p[0].to_f32, p[1].to_f32)
        .rotate_z((@rotation.sample(time)[0] * ::Math::PI / 180).to_f32)
        .scale((s[0] / 100).to_f32, (s[1] / 100).to_f32)
        .translate(-a[0].to_f32, -a[1].to_f32)
    end

    def opacity(time : Time::Span) : Float32
      (@opacity.sample(time)[0] / 100).clamp(0.0, 1.0).to_f32
    end
  end

  private abstract class Content
    abstract def drawing(time : Time::Span) : Graphics::Drawing
  end

  private class Group < Content
    @children : Array(Content)
    @transform : Transform
    @last : Tuple(Graphics::Drawing, Garnet::Math::Mat4, Float32)? = nil
    @result : Graphics::Drawing? = nil
    @content : Graphics::Drawing? = nil
    @parts : Array(Graphics::Drawing)? = nil

    def initialize(items : Array(Input), fps : Float64)
      @children = [] of Content
      @transform = Transform.new(nil, fps)
      paths = [] of Input
      paints = [] of Input
      items.each do |item|
        case item["ty"].string
        when "gr"
          item.only("ty it nm mn ix hd np cix bm")
          item.optional("bm").try { |v| v.fail("blend mode unsupported") unless v.number == 0 }
          @children << Group.new(item["it"].array, fps)
        when "tr"
          item.only("ty a p s r o nm mn ix hd")
          @transform = Transform.new(item, fps)
        when "sh", "rc", "el"
          paths << item
        when "fl", "st"
          paints << item
        else
          item["ty"].fail("unsupported shape type")
        end
        item.optional("hd").try { |hd| hd.fail("hidden shapes unsupported") if hd.boolean }
      end
      if !paints.empty? && items.any? { |item| item["ty"].string == "gr" }
        paints.first.fail("styles spanning nested groups unsupported")
      end
      # A shape group's styles apply to the preceding paths. Reject interleaved
      # scope changes rather than applying a later style to the wrong geometry.
      seen_paint = false
      items.each do |item|
        type = item["ty"].string
        seen_paint = true if type == "fl" || type == "st"
        item.fail("interleaved geometry/style scope unsupported") if seen_paint && {"sh", "rc", "el", "gr"}.includes?(type)
      end
      # Like layers, shape groups are a front-to-back authoring stack.
      @children.reverse!
      paints.reverse_each { |paint| @children << Painted.new(paths, paint, fps) }
    end

    def drawing(time : Time::Span) : Graphics::Drawing
      parts = @children.map(&.drawing(time))
      content = if old = @content
                  if @parts == parts
                    old
                  else
                    Graphics::Drawing.new(parts.map { |part| Graphics::PictureOp.new(part).as(Graphics::DrawingOp) })
                  end
                else
                  Graphics::Drawing.new(parts.map { |part| Graphics::PictureOp.new(part).as(Graphics::DrawingOp) })
                end
      @parts = parts
      @content = content
      matrix, opacity = @transform.matrix(time), @transform.opacity(time)
      key = {content, matrix, opacity}
      return @result.not_nil! if @last == key
      @last = key
      moved = Graphics::Drawing.new([Graphics::PictureOp.new(content, matrix).as(Graphics::DrawingOp)])
      @result = opacity == 1 ? moved : Graphics::Drawing.new([Graphics::LayerOp.new(moved, opacity).as(Graphics::DrawingOp)])
    end
  end

  private class Painted < Content
    @paths : Array(Geometry)
    @color : Property
    @opacity : Property
    @width : Property?
    @dashes = [] of Property
    @dash_offset : Property?
    @style : Vector::Stroke
    @rule : Vector::FillRule
    @last : Array(Array(Float64))? = nil
    @result : Graphics::Drawing? = nil
    @last_paths : Array(Vector::Path)? = nil

    def initialize(paths : Array(Input), paint : Input, fps : Float64)
      paint.only("ty c o r w lc lj ml nm mn ix hd bm d")
      paint.optional("bm").try { |v| v.fail("blend mode unsupported") unless v.number == 0 }
      @paths = paths.map { |path| Geometry.new(path, fps) }
      @color = Property.new(paint["c"], 4, fps)
      @opacity = Property.new(paint["o"], 1, fps)
      @width = paint["ty"].string == "st" ? Property.new(paint["w"], 1, fps) : nil
      if pattern = paint.optional("d")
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
      cap = (paint.optional("lc").try(&.number) || 1).to_i
      join = (paint.optional("lj").try(&.number) || 1).to_i
      paint.fail("invalid stroke cap/join") unless (1..3).includes?(cap) && (1..3).includes?(join)
      @style = Vector::Stroke.new(cap: Vector::LineCap.from_value(cap - 1), join: Vector::LineJoin.from_value(join - 1), miter_limit: paint.optional("ml").try(&.number) || 4.0)
      rule = paint.optional("r").try(&.number) || 1.0
      paint.fail("invalid fill rule") unless rule == 1 || rule == 2
      @rule = rule == 2 ? Vector::FillRule::EvenOdd : Vector::FillRule::NonZero
    end

    def drawing(time : Time::Span) : Graphics::Drawing
      color, opacity = @color.sample(time), @opacity.sample(time)[0]
      width = @width.try(&.sample(time)[0])
      dashes = @dashes.map { |property| property.sample(time)[0] }
      offset = @dash_offset.try(&.sample(time)[0]) || 0.0
      # Invalid negative patterns fall back to a solid stroke, as do all-zero
      # patterns in the shared Stroke implementation. Odd patterns repeat there.
      dashes.clear if dashes.any? { |length| length < 0 }
      paths = @paths.map(&.path(time))
      signature = [color, [opacity, width || -1.0, offset], dashes]
      return @result.not_nil! if @last == signature && @last_paths == paths
      @last = signature
      @last_paths = paths
      rgba = Garnet::Color.new(linear(color[0]), linear(color[1]), linear(color[2]), (color[3] * opacity / 100).clamp(0.0, 1.0).to_f32)
      # Combine paths before filling, preserving holes and the chosen fill rule.
      combined = Vector::Path.new(paths.flat_map(&.commands))
      @result = Graphics::Drawing.record do |canvas|
        if width
          canvas.stroke(combined, rgba, Vector::Stroke.new(width, @style.cap, @style.join, @style.miter_limit, dashes: dashes, dash_offset: offset)) if width > 0
        else
          canvas.fill(combined, rgba, @rule)
        end
      end
    end

    private def linear(value : Float64) : Float32
      s = value.clamp(0.0, 1.0)
      (s <= 0.04045 ? s / 12.92 : ((s + 0.055) / 1.055) ** 2.4).to_f32
    end
  end

  private class Geometry
    @position : Property?
    @size : Property?
    @radius : Property?
    @path_property : PathProperty?
    @last : Array(Float64)? = nil
    @result : Vector::Path? = nil

    def initialize(input : Input, fps : Float64)
      @type = input["ty"].string
      input.only("ty ks p s r d nm mn ix hd")
      direction = input.optional("d").try(&.number) || 1.0
      input.fail("reverse shape direction unsupported") unless direction == 1
      if @type == "sh"
        @path_property = PathProperty.new(input["ks"], fps)
      else
        @position = Property.new(input["p"], 2, fps)
        @size = Property.new(input["s"], 2, fps)
        @radius = Property.new(input["r"], 1, fps) if @type == "rc"
      end
    end

    def path(time : Time::Span) : Vector::Path
      if property = @path_property
        return property.sample(time)
      end
      p, s = @position.not_nil!.sample(time), @size.not_nil!.sample(time)
      r = @radius.try(&.sample(time)[0]) || 0.0
      key = p + s + [r]
      return @result.not_nil! if @last == key
      @last = key
      raise ParseError.new("negative shape dimensions") if s.any? { |v| v < 0 } || r < 0
      @result = if @type == "rc"
                  Vector::Path.round_rect(p[0] - s[0]/2, p[1] - s[1]/2, s[0], s[1], {r, s[0]/2, s[1]/2}.min)
                else
                  Vector::Path.build { |b| b.ellipse(p[0], p[1], s[0]/2, s[1]/2, 0, 0, 2 * ::Math::PI); b.close }
                end
    end
  end

  private class Layer
    getter index : Int32
    getter parent : Int32?
    getter transform : Transform
    getter start : Float64
    getter stretch : Float64
    @content : Group

    def initialize(input : Input, fps : Float64)
      input.only("ddd ind ty nm sr ks ao shapes ip op st bm parent hd cl ln")
      input.optional("ddd").try { |v| v.fail("3D unsupported") unless v.number == 0 }
      input.optional("bm").try { |v| v.fail("blend modes unsupported") unless v.number == 0 }
      input.optional("ao").try { |v| v.fail("auto orientation unsupported") unless v.number == 0 }
      type = input["ty"].number
      input["ty"].fail("only shape and null layers supported") unless type == 4 || type == 3
      @index = input["ind"].integer
      @parent = input.optional("parent").try(&.integer)
      @transform = Transform.new(input.optional("ks"), fps)
      @start = input.optional("st").try(&.number) || 0.0
      input.fail("nonzero layer start offsets unsupported") unless @start == 0
      @stretch = input.optional("sr").try(&.number) || 1.0
      input.fail("time stretching unsupported") unless @stretch == 1
      @in_point = input["ip"].number
      @out_point = input["op"].number
      input.fail("invalid layer interval") unless @out_point >= @in_point
      @hidden = input.optional("hd").try(&.boolean) || false
      @content = Group.new(type == 4 ? input["shapes"].array : [] of Input, fps)
    end

    def visible?(frame : Float64) : Bool
      !@hidden && frame >= @in_point && frame < @out_point
    end

    def drawing(time : Time::Span) : Graphics::Drawing
      @content.drawing(time)
    end
  end

  class Document
    getter duration : Time::Span
    getter target : Graphics::RenderTarget
    getter frame_rate : Float64
    @layers : Array(Layer)
    @by_index : Hash(Int32, Layer)

    def self.parse(source : String, max_bytes : Int32 = 1_048_576, max_depth : Int32 = 64, max_items : Int32 = 20_000) : Document
      raise ParseError.new("$: input exceeds byte limit") unless max_bytes > 0 && source.bytesize <= max_bytes
      raise ArgumentError.new("Lottie parse limits must be positive") unless max_depth > 0 && max_items > 0
      parser = JSON::Parser.new(source)
      parser.max_nesting = max_depth
      root = parser.parse
      count = 0
      visit = uninitialized Proc(JSON::Any, Nil)
      visit = ->(item : JSON::Any) do
        count += 1
        raise ParseError.new("$: input exceeds item limit") if count > max_items
        item.as_a?.try(&.each { |child| visit.call(child) })
        item.as_h?.try(&.each_value { |child| visit.call(child) })
        nil
      end
      visit.call(root)
      new(Input.new(root))
    rescue ex : JSON::ParseException
      raise ParseError.new("$: #{ex.message}")
    end

    # Reads and parses a Lottie JSON document from *source* with the limits of `.parse`.
    #
    # Reads at most *max_bytes* plus one byte.
    #
    # ```
    # document = Garnet::Lottie::Document.load(Garnet::Content::FileSource.new("spinner.json"))
    # player = document.instantiate(:loop)
    # ```
    def self.load(source : Garnet::Content::Source, max_bytes : Int32 = 1_048_576, max_depth : Int32 = 64, max_items : Int32 = 20_000) : Document
      raise ArgumentError.new("Lottie parse limits must be positive") unless max_bytes > 0
      parse(source.open { |io| IO::Sized.new(io, max_bytes.to_i64 + 1).gets_to_end }, max_bytes, max_depth, max_items)
    end

    private def initialize(root : Input)
      root.only("v fr ip op w h nm ddd assets layers markers meta")
      root.optional("ddd").try { |v| v.fail("3D unsupported") unless v.number == 0 }
      root.optional("assets").try { |v| v.fail("assets unsupported") unless v.array.empty? }
      @frame_rate = root["fr"].number
      root["fr"].fail("frame rate must be positive") unless @frame_rate > 0
      @in_point = root["ip"].number
      @out_point = root["op"].number
      root.fail("composition interval must be positive") unless @out_point > @in_point
      @duration = root["op"].span((@out_point - @in_point) / @frame_rate)
      # Ping-pong doubles the duration in Timeline's Int64 phase arithmetic.
      root["op"].fail("unsupported time range for playback cycle") if @duration.total_seconds > 4e9
      root.fail("composition duration must be at least one nanosecond") unless @duration > Time::Span.zero
      width, height = root["w"].number, root["h"].number
      root.fail("dimensions must be integers within 1..16384") unless {width, height}.all? { |v| v == v.floor && v >= 1 && v <= 16384 }
      @target = Graphics::RenderTarget.new(width.to_i, height.to_i)
      @layers = root["layers"].array.map { |input| Layer.new(input, @frame_rate) }
      @by_index = @layers.to_h { |layer| {layer.index, layer} }
      root["layers"].fail("duplicate layer indices") unless @by_index.size == @layers.size
      @layers.each do |layer|
        visited = Set(Int32).new
        current = layer
        while parent = current.parent
          root["layers"].fail("cyclic or missing parent") if visited.includes?(parent) || !@by_index.has_key?(parent)
          visited << parent
          current = @by_index[parent]
        end
      end
    end

    # Creates a `Player` for this document. Use `#instantiate`.
    @[Deprecated("Use `Garnet::Lottie::Document#instantiate`")]
    def player(mode : Animation::PlaybackMode = Animation::PlaybackMode::Once) : Player
      instantiate(mode)
    end

    # Creates a `Player` for this document, like `Spine::Asset#instantiate`,
    # `Effekseer::Asset#instantiate` and `Model::Asset#instantiate`.
    #
    # Players start unpaused unless *paused* is true.
    def instantiate(mode : Animation::PlaybackMode = Animation::PlaybackMode::Once, *, paused : Bool = false) : Player
      Player.new(self, mode, paused: paused)
    end

    # Evaluates the composition at *time* relative to its in-point.
    #
    # Returns an empty drawing before zero and at or after the document duration.
    def sample(time : Time::Span) : Graphics::Drawing
      return Graphics::Drawing.new([] of Graphics::DrawingOp) if time < Time::Span.zero || time >= @duration
      frame = @in_point + time.total_seconds * @frame_rate
      operations = [] of Graphics::DrawingOp
      @layers.reverse_each do |layer|
        next unless layer.visible?(frame)
        local = ((frame - layer.start) / @frame_rate).seconds
        content = layer.drawing(local)
        matrix = layer.transform.matrix(local)
        current = layer
        while parent = current.parent
          ancestor = @by_index[parent]
          matrix = ancestor.transform.matrix(((frame - ancestor.start) / @frame_rate).seconds) * matrix
          current = ancestor
        end
        opacity = layer.transform.opacity(local)
        content = Graphics::Drawing.new([Graphics::LayerOp.new(content, opacity).as(Graphics::DrawingOp)]) unless opacity == 1
        operations << Graphics::PictureOp.new(content, matrix)
      end
      Graphics::Drawing.new(operations)
    end
  end

  # Plays a document on an explicit clock and exposes the sampled drawing.
  #
  # Players start unpaused, like the Spine, Effekseer and Model players: each
  # `#advance` moves the playhead until `#pause`. *mode* chooses whether the
  # composition plays once, loops or ping-pongs.
  class Player
    # The clock driving this player. Its `playing?` mirrors `!paused?` until a once-mode player finishes.
    getter timeline : Animation::Timeline
    # The drawing sampled at the current playhead.
    getter drawing : Signals::Readable(Graphics::Drawing)

    def initialize(document : Document, mode : Animation::PlaybackMode, *, paused : Bool = false)
      @timeline = Animation::Timeline.new(document.duration, mode)
      @drawing = Signals::Computed.new { document.sample(@timeline.time.get) }
      @timeline.play unless paused
    end

    # The current playhead.
    def time : Time::Span
      @timeline.time.get
    end

    # The composition duration.
    def duration : Time::Span
      @timeline.duration
    end

    # Reports whether a once-mode player reached the end.
    def finished? : Bool
      @timeline.mode.once? && time >= duration
    end

    # Reports whether `#advance` is a no-op because the player was paused.
    def paused? : Bool
      !@timeline.playing? && !finished?
    end

    # Holds the playhead.
    def pause : Nil
      @timeline.pause
    end

    # Lets `#advance` move the playhead again.
    def resume : Nil
      @timeline.play
    end

    # Resumes playback, restarting a finished once-mode player from zero.
    def play : Nil
      @timeline.reset if finished?
      @timeline.play
    end

    # Moves the playhead to *time*, clamped to the duration, without crossing markers.
    def seek(time : Time::Span) : Nil
      @timeline.seek(time)
    end

    # Moves the playhead by *delta* unless paused.
    def advance(delta : Time::Span) : Nil
      @timeline.advance(delta)
    end

    # Moves the playhead by *delta* unless paused and returns the markers of *events* crossed.
    def advance(delta : Time::Span, events : Animation::EventTrack(T)) : Array(Animation::Marker(T)) forall T
      @timeline.advance(delta, events)
    end

    @[Deprecated("Pass the delta as a `Time::Span`.")]
    def advance(seconds : Float32) : Nil
      advance(seconds.to_f64.seconds)
    end
  end
end

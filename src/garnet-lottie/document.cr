module Garnet::Lottie
  private class Layer
    getter index : Int32
    getter parent : Int32?
    getter transform : Transform
    getter start : Float64
    getter stretch : Float64
    getter blend : Graphics::BlendMode
    getter matte_type : Int32?
    getter matte_parent : Int32?
    getter? matte_source : Bool
    getter ref_id : String?
    @layer_type : Int32
    @in_point : Float64
    @out_point : Float64
    @hidden : Bool
    @content : Group?
    @masks : Array(Mask)
    @time_remap : Property?
    @precomp_size : Tuple(Float32, Float32)?
    @solid_drawing : Graphics::Drawing?

    def initialize(input : Input, fps : Float64)
      input.only("ddd ind ty nm sr ks ao shapes ip op st bm parent hd cl ln masksProperties tt td tp refId w h tm sc sw sh hasMask")
      input.optional("ddd").try { |val| val.fail("3D unsupported") unless val.number == 0 }
      input.optional("ao").try { |val| val.fail("auto orientation unsupported") unless val.number == 0 }
      @blend = Blend.parse(input.optional("bm"))
      layer_type = input["ty"].integer
      unless {0, 1, 3, 4}.includes?(layer_type)
        input["ty"].fail("unsupported layer type #{layer_type}")
      end
      @layer_type = layer_type
      @index = input["ind"].integer
      @parent = input.optional("parent").try(&.integer)
      @transform = Transform.new(input.optional("ks"), fps)
      @start = input.optional("st").try(&.number) || 0.0
      @stretch = input.optional("sr").try(&.number) || 1.0
      input["sr"].fail("time stretch must be nonzero") if @stretch.abs <= 1e-9
      @in_point = input["ip"].number
      @out_point = input["op"].number
      input.fail("invalid layer interval") unless @out_point >= @in_point
      @hidden = input.optional("hd").try(&.boolean) || false
      @matte_source = (input.optional("td").try(&.integer) || 0) != 0
      if matte = input.optional("tt")
        code = matte.integer
        matte.fail("track matte type must be 0..4") unless (0..4).includes?(code)
        @matte_type = code > 0 ? code : nil
      end
      @matte_parent = input.optional("tp").try(&.integer)
      @masks = parse_masks(input, fps)
      @content = nil
      @ref_id = nil
      @time_remap = nil
      @precomp_size = nil
      @solid_drawing = nil
      parse_payload(input, fps)
    end

    def visible?(frame : Float64) : Bool
      !@hidden && frame >= @in_point && frame < @out_point
    end

    def local_time(frame : Float64, fps : Float64) : Time::Span
      ((frame - @start) / (@stretch * fps)).seconds
    end

    def drawing(local : Time::Span, precomps : Hash(String, Composition), fps : Float64) : Graphics::Drawing
      base = case @layer_type
             when 4
               @content.not_nil!.drawing(local)
             when 0
               sample_precomp(local, precomps, fps)
             when 1
               @solid_drawing.not_nil!
             else
               Graphics::Drawing.new([] of Graphics::DrawingOp)
             end
      apply_masks(base, local)
    end

    private def parse_masks(input : Input, fps : Float64) : Array(Mask)
      list = input.optional("masksProperties")
      return [] of Mask unless list
      list.array.map { |entry| Mask.new(entry, fps) }
    end

    private def parse_payload(input : Input, fps : Float64) : Nil
      case @layer_type
      when 4
        @content = Group.new(input["shapes"].array, fps)
      when 0
        @ref_id = input["refId"].string
        @time_remap = input.optional("tm").try { |prop| Property.new(prop, 1, fps) }
        if (width = input.optional("w")) && (height = input.optional("h"))
          @precomp_size = {width.number.to_f32, height.number.to_f32}
        end
      when 1
        @solid_drawing = build_solid(input)
      end
    end

    private def build_solid(input : Input) : Graphics::Drawing
      hex = input["sc"].string
      width = input["sw"].number
      height = input["sh"].number
      color = parse_hex_color(hex, input["sc"])
      rect = Vector::Path.rect(0.0, 0.0, width, height)
      Graphics::Drawing.record(&.fill(rect, color))
    end

    private def parse_hex_color(hex : String, input : Input) : Garnet::Color
      clean = hex.starts_with?('#') ? hex[1..] : hex
      input.fail("invalid solid color #{hex}") unless clean.size == 6
      red = clean[0, 2].to_i?(16)
      green = clean[2, 2].to_i?(16)
      blue = clean[4, 2].to_i?(16)
      input.fail("invalid solid color #{hex}") unless red && green && blue
      Garnet::Color.new(
        Blend.srgb_to_linear(red / 255.0),
        Blend.srgb_to_linear(green / 255.0),
        Blend.srgb_to_linear(blue / 255.0),
        1_f32
      )
    end

    private def sample_precomp(local : Time::Span, precomps : Hash(String, Composition), fps : Float64) : Graphics::Drawing
      comp = precomps[@ref_id.not_nil!]
      comp_frame = if remap = @time_remap
                     remap.sample(local)[0] * comp.frame_rate
                   else
                     local.total_seconds * fps
                   end
      drawn = comp.sample_frame(comp_frame, precomps)
      if size = @precomp_size
        clip = Graphics::RectangleClip.new(size[0], size[1])
        Graphics::Drawing.new([Graphics::RectangleClipOp.new(drawn, clip, Garnet::Math::Mat4.identity).as(Graphics::DrawingOp)])
      else
        drawn
      end
    end

    private def apply_masks(drawing : Graphics::Drawing, local : Time::Span) : Graphics::Drawing
      result = drawing
      @masks.each { |mask| result = mask.apply(result, local) }
      result
    end
  end

  private class Composition
    getter frame_rate : Float64
    getter layers : Array(Layer)
    @by_index : Hash(Int32, Layer)
    @matte_consumers : Set(Int32)

    def initialize(layers_input : Input, @frame_rate : Float64)
      @layers = layers_input.array.map { |input| Layer.new(input, @frame_rate) }
      @by_index = @layers.to_h { |layer| {layer.index, layer} }
      layers_input.fail("duplicate layer indices") unless @by_index.size == @layers.size
      validate_parents(layers_input)
      @matte_consumers = collect_matte_sources
    end

    def validate_precomps(precomps : Hash(String, Composition), root_input : Input, visiting : Set(String)) : Nil
      @layers.each do |layer|
        next unless ref = layer.ref_id
        root_input.fail("missing precomp asset #{ref}") unless precomps.has_key?(ref)
        root_input.fail("cyclic precomp reference #{ref}") if visiting.includes?(ref)
        visiting << ref
        precomps[ref].validate_precomps(precomps, root_input, visiting)
        visiting.delete(ref)
      end
    end

    def sample_frame(frame : Float64, precomps : Hash(String, Composition)) : Graphics::Drawing
      operations = [] of Graphics::DrawingOp
      (@layers.size - 1).downto(0) do |pos|
        layer = @layers[pos]
        next if layer.matte_source? || @matte_consumers.includes?(layer.index)
        next unless layer.visible?(frame)
        rendered = render_layer(layer, frame, precomps)
        if matte_code = layer.matte_type
          matte_layer = resolve_matte_layer(layer, pos)
          rendered = apply_track_matte(rendered, matte_layer, matte_code, frame, precomps)
        end
        operations << rendered
      end
      Graphics::Drawing.new(operations)
    end

    private def render_layer(layer : Layer, frame : Float64, precomps : Hash(String, Composition)) : Graphics::DrawingOp
      local = layer.local_time(frame, @frame_rate)
      content = layer.drawing(local, precomps, @frame_rate)
      matrix = composed_matrix(layer, frame)
      opacity = layer.transform.opacity(local)
      content = Graphics::Drawing.new([Graphics::LayerOp.new(content, opacity).as(Graphics::DrawingOp)]) unless opacity == 1
      op : Graphics::DrawingOp = Graphics::PictureOp.new(content, matrix)
      if layer.blend.normal?
        op
      else
        Graphics::BlendOp.new(Graphics::Drawing.new([op.as(Graphics::DrawingOp)]), layer.blend)
      end
    end

    private def composed_matrix(layer : Layer, frame : Float64) : Garnet::Math::Mat4
      local = layer.local_time(frame, @frame_rate)
      matrix = layer.transform.matrix(local)
      current = layer
      while parent = current.parent
        ancestor = @by_index[parent]
        matrix = ancestor.transform.matrix(ancestor.local_time(frame, @frame_rate)) * matrix
        current = ancestor
      end
      matrix
    end

    private def resolve_matte_layer(layer : Layer, pos : Int32) : Layer?
      if explicit = layer.matte_parent
        return @by_index[explicit]?
      end
      pos > 0 ? @layers[pos - 1] : nil
    end

    private def apply_track_matte(target_op : Graphics::DrawingOp, matte_layer : Layer?,
                                  matte_code : Int32, frame : Float64,
                                  precomps : Hash(String, Composition)) : Graphics::DrawingOp
      mask_mode = (matte_code == 3 || matte_code == 4) ? Graphics::MaskMode::Luminance : Graphics::MaskMode::Alpha
      inverted = (matte_code == 2 || matte_code == 4)
      matte_drawing = if matte_layer && matte_layer.visible?(frame)
                        Graphics::Drawing.new([render_layer(matte_layer, frame, precomps)])
                      else
                        Graphics::Drawing.new([] of Graphics::DrawingOp)
                      end
      Graphics::LayerOp.new(Graphics::Drawing.new([target_op]), 1_f32, matte_drawing, mask_mode, inverted: inverted)
    end

    private def validate_parents(layers_input : Input) : Nil
      @layers.each do |layer|
        visited = Set(Int32).new
        current = layer
        while parent = current.parent
          layers_input.fail("cyclic or missing parent") if visited.includes?(parent) || !@by_index.has_key?(parent)
          visited << parent
          current = @by_index[parent]
        end
      end
    end

    private def collect_matte_sources : Set(Int32)
      sources = Set(Int32).new
      @layers.each_with_index do |layer, pos|
        next unless layer.matte_type
        if explicit = layer.matte_parent
          sources << explicit
        elsif pos > 0
          sources << @layers[pos - 1].index
        end
      end
      sources
    end
  end

  class Document
    getter duration : Time::Span
    getter target : Graphics::RenderTarget
    getter frame_rate : Float64
    @composition : Composition
    @precomps : Hash(String, Composition)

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
      root.optional("ddd").try { |val| val.fail("3D unsupported") unless val.number == 0 }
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
      root.fail("dimensions must be integers within 1..16384") unless {width, height}.all? { |val| val == val.floor && val >= 1 && val <= 16384 }
      @target = Graphics::RenderTarget.new(width.to_i, height.to_i)
      @precomps = parse_assets(root.optional("assets"))
      @composition = Composition.new(root["layers"], @frame_rate)
      @composition.validate_precomps(@precomps, root, Set(String).new)
    end

    private def parse_assets(assets_input : Input?) : Hash(String, Composition)
      result = {} of String => Composition
      return result unless assets_input
      assets_input.array.each do |asset|
        if layers = asset.optional("layers")
          asset.only("id nm fr w h layers")
          id = asset["id"].string
          asset["id"].fail("duplicate precomp asset id #{id}") if result.has_key?(id)
          fps = asset.optional("fr").try(&.number) || @frame_rate
          asset.fail("precomp frame rate must be positive") unless fps > 0
          result[id] = Composition.new(layers, fps)
        else
          asset.fail("unsupported non-precomp asset")
        end
      end
      result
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
      @composition.sample_frame(frame, @precomps)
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
    @drawing : Graphics::Drawing
    @sampled_at : UInt64
    @revision = 0_u64
    @texture : Graphics::Texture?
    @texture_key = {0_u64, 0, 0, 0}
    @texture_renderer : Graphics::DrawingRenderer?

    def initialize(@document : Document, mode : Animation::PlaybackMode, *, paused : Bool = false)
      @timeline = Animation::Timeline.new(document.duration, mode)
      @drawing = document.sample(@timeline.time)
      @sampled_at = @timeline.revision
      @timeline.play unless paused
    end

    # The drawing sampled at the current playhead.
    #
    # Pull-based: the player resamples its document only when the timeline's
    # `Animation::Timeline#revision` changed since the last read, so repeated
    # reads in one frame return the same drawing.
    def drawing : Graphics::Drawing
      refresh
      @drawing
    end

    # Increments each time `#drawing` resamples to a new drawing. Hosts can
    # compare it with a stored value to skip republishing.
    def revision : UInt64
      refresh
      @revision
    end

    # Renders `#drawing` with *renderer*, reusing the previous texture while
    # the drawing, renderer, target size and *samples* are unchanged.
    def render(renderer : Graphics::DrawingRenderer, target : Graphics::RenderTarget, samples : Int32 = 2) : Graphics::Texture
      key = {revision, target.width, target.height, samples}
      if (texture = @texture) && key == @texture_key && @texture_renderer.same?(renderer)
        return texture
      end
      texture = renderer.render(drawing, target, samples)
      @texture = texture
      @texture_key = key
      @texture_renderer = renderer
      texture
    end

    # The current playhead.
    def time : Time::Span
      @timeline.time
    end

    private def refresh : Nil
      return if @sampled_at == @timeline.revision
      @sampled_at = @timeline.revision
      next_drawing = @document.sample(@timeline.time)
      return if next_drawing.same?(@drawing)
      @drawing = next_drawing
      @revision &+= 1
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

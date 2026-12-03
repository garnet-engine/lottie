module Garnet::Lottie
  # Base class for errors raised by `garnet-lottie`.
  class Error < Garnet::Error
  end

  # Raised for malformed, unsupported or oversized Lottie input. The message
  # starts with the JSON location of the problem.
  class ParseError < Error
  end

  # JSON locations survive parsing so unsupported semantics never vanish silently.
  private struct Input
    getter value : JSON::Any
    getter location : String

    def initialize(@value, @location = "$")
    end

    def [](key : String) : Input
      item = value.as_h?.try(&.[key]?)
      fail("missing #{key}") unless item
      Input.new(item.not_nil!, "#{location}.#{key}")
    end

    def optional(key : String) : Input?
      value.as_h?.try(&.[key]?).try { |item| Input.new(item, "#{location}.#{key}") }
    end

    def number : Float64
      result = value.as_i64?.try(&.to_f64) || value.as_f?
      fail("expected finite number") unless result && result.finite? && result.abs <= 1e9
      result.not_nil!
    end

    def string : String
      value.as_s? || fail("expected string")
    end

    def integer : Int32
      n = number
      fail("expected integer") unless n == n.floor
      n.to_i
    end

    def boolean : Bool
      result = value.as_bool?
      fail("expected boolean") if result.nil?
      result.not_nil!
    end

    def span(seconds : Float64) : Time::Span
      # Timeline stores signed Int64 nanoseconds; leave room for float rounding.
      fail("unsupported time range") unless seconds.finite? && seconds.abs <= 9e9
      seconds.seconds
    end

    def array : Array(Input)
      items = value.as_a? || fail("expected array")
      items.map_with_index { |item, index| Input.new(item, "#{location}[#{index}]") }
    end

    def only(keys : String) : Nil
      object = value.as_h? || fail("expected object")
      object.each_key { |key| Input.new(object[key], "#{location}.#{key}").fail("unsupported property") unless keys.split.includes?(key) }
    end

    def fail(message : String) : NoReturn
      raise ParseError.new("#{location}: #{message}")
    end
  end

  private class Property
    @tracks : Array(Animation::Track(Float64))

    def initialize(input : Input, dimensions : Int32, fps : Float64, @third_component : Float64 = 0.0)
      input.only("a k ix nm mn hd")
      animated = input.optional("a").try(&.number) || 0.0
      source = input["k"]
      if animated == 0
        values = numbers(source, dimensions)
        @tracks = values.map { |value| Animation::Tracks.float64([Animation::Keyframe.new(0.seconds, value)]) }
      elsif animated == 1
        frames = source.array
        source.fail("empty keyframes") if frames.empty?
        keys = Array(Array(Animation::Keyframe(Float64))).new(dimensions) { [] of Animation::Keyframe(Float64) }
        previous = -Float64::INFINITY
        frames.each_with_index do |frame, index|
          frame.only("t s e i o h n")
          t = frame["t"].number
          frame.fail("keyframe times must increase") unless t > previous
          previous = t
          start = frame.optional("s") || (index > 0 ? frames[index - 1].optional("e") : nil)
          frame.fail("missing keyframe value") unless start
          values = numbers(start.not_nil!, dimensions)
          dimensions.times do |component|
            easing = self.class.easing(frame, component)
            keys[component] << Animation::Keyframe.new(frame["t"].span(t / fps), values[component], easing)
          end
          # Legacy end values may be omitted, but discontinuous segment endpoints
          # require a distinct representation; do not silently interpolate wrongly.
          if finish = frame.optional("e")
            if following = frames[index + 1]?
              if next_start = following.optional("s")
                frame.fail("discontinuous end values unsupported") unless numbers(finish, dimensions) == numbers(next_start, dimensions)
              end
            end
          end
        end
        @tracks = keys.map { |items| Animation::Tracks.float64(items) }
      else
        input.fail("animation flag must be 0 or 1")
      end
    end

    private def numbers(input : Input, dimensions : Int32) : Array(Float64)
      values = input.value.as_a? ? input.array.map(&.number) : [input.number]
      input.fail("expected #{dimensions} components") unless values.size == dimensions || (dimensions == 2 && values.size == 3)
      input.fail("3D coordinates unsupported") if dimensions == 2 && values.size == 3 && values[2] != @third_component
      values.first(dimensions)
    end

    def self.easing(frame : Input, component : Int32 = 0, bounded : Bool = false) : Animation::Easing
      hold = frame.optional("h").try(&.integer) || 0
      frame["h"].fail("hold flag must be 0 or 1") unless hold == 0 || hold == 1
      incoming, outgoing = frame.optional("i"), frame.optional("o")
      frame.fail("both easing handles required") if incoming.nil? != outgoing.nil?
      return Animation::Hold.instance if hold == 1
      return Animation::Linear.instance unless incoming && outgoing
      x1, y1 = handle(outgoing, "x", component), handle(outgoing, "y", component)
      x2, y2 = handle(incoming, "x", component), handle(incoming, "y", component)
      outgoing["y"].fail("overshooting path easing unsupported") if bounded && !(0.0..1.0).includes?(y1)
      incoming["y"].fail("overshooting path easing unsupported") if bounded && !(0.0..1.0).includes?(y2)
      Animation::CubicBezier.new(x1, y1, x2, y2)
    end

    private def self.handle(input : Input, key : String, component : Int32) : Float64
      input.only("x y")
      item = input[key]
      result = if item.value.as_a?
                 values = item.array
                 item.fail("empty easing handle") if values.empty?
                 (values[component]? || values.first).number
               else
                 item.number
               end
      item.fail("Bezier time control must be within 0..1") if key == "x" && !(0.0..1.0).includes?(result)
      result
    end

    def sample(time : Time::Span) : Array(Float64)
      @tracks.map(&.sample(time))
    end
  end

  # Variable-length animated numeric array property (used by gradient stops `g.k`).
  private class VariableProperty
    @tracks : Array(Animation::Track(Float64))

    def initialize(input : Input, fps : Float64, *, min_count : Int32 = 1)
      input.only("a k ix nm mn hd")
      animated = input.optional("a").try(&.number) || 0.0
      source = input["k"]
      if animated == 0
        values = source.array.map(&.number)
        source.fail("expected at least #{min_count} values") if values.size < min_count
        @tracks = values.map { |value| Animation::Tracks.float64([Animation::Keyframe.new(0.seconds, value)]) }
      elsif animated == 1
        @tracks = parse_keyframes(source, fps, min_count)
      else
        input.fail("animation flag must be 0 or 1")
      end
    end

    private def parse_keyframes(source : Input, fps : Float64, min_count : Int32) : Array(Animation::Track(Float64))
      frames = source.array
      source.fail("empty keyframes") if frames.empty?
      first_start = frames.first.optional("s") || frames.first.fail("missing keyframe value")
      dimensions = first_start.array.size
      first_start.fail("expected at least #{min_count} values") if dimensions < min_count
      keys = Array(Array(Animation::Keyframe(Float64))).new(dimensions) { [] of Animation::Keyframe(Float64) }
      previous = -Float64::INFINITY
      frames.each_with_index do |frame, index|
        frame.only("t s e i o h n")
        time_val = frame["t"].number
        frame.fail("keyframe times must increase") unless time_val > previous
        previous = time_val
        start = frame.optional("s") || (index > 0 ? frames[index - 1].optional("e") : nil)
        frame.fail("missing keyframe value") unless start
        values = start.array.map(&.number)
        start.fail("expected #{dimensions} values") unless values.size == dimensions
        span = frame["t"].span(time_val / fps)
        dimensions.times do |component|
          keys[component] << Animation::Keyframe.new(span, values[component], Property.easing(frame, component))
        end
      end
      keys.map { |items| Animation::Tracks.float64(items) }
    end

    def sample(time : Time::Span) : Array(Float64)
      @tracks.map(&.sample(time))
    end
  end
end

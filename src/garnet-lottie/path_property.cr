module Garnet::Lottie
  private class PathProperty
    @track : Animation::Track(Vector::Path)
    @topology : Tuple(Int32, Bool)? = nil
    @last : Vector::Path? = nil

    def initialize(input : Input, fps : Float64)
      input.only("a k ix nm mn hd")
      animated = input.optional("a").try(&.integer) || 0
      source = input["k"]
      keys = [] of Animation::Keyframe(Vector::Path)
      if animated == 0
        keys << Animation::Keyframe.new(0.seconds, decode(source))
      elsif animated == 1
        frames = source.array
        source.fail("empty path keyframes") if frames.empty?
        ends = [] of Vector::Path?
        previous : Time::Span? = nil
        frames.each_with_index do |frame, index|
          frame.only("t s e i o h n")
          time = frame["t"].span(frame["t"].number / fps)
          frame["t"].fail("keyframe times must increase at nanosecond precision") if previous && time <= previous
          previous = time
          start = frame.optional("s") || (index > 0 ? frames[index - 1].optional("e") : nil)
          frame.fail("missing path keyframe value") unless start
          path = wrapped(start.not_nil!)
          keys << Animation::Keyframe.new(time, path, Property.easing(frame, bounded: true))
          ends << frame.optional("e").try { |value| wrapped(value) }
        end
        ends.each_with_index do |finish, index|
          if finish && (following = keys[index + 1]?)
            frames[index]["e"].fail("discontinuous end values unsupported") unless finish.commands == following.value.commands
          end
        end
      else
        input.fail("animation flag must be 0 or 1")
      end
      @track = Animation::Track(Vector::Path).new(keys) do |from, to, amount|
        amount == 0 ? from : (amount == 1 ? to : from.morph(to, amount))
      end
    end

    private def wrapped(input : Input) : Vector::Path
      items = input.array
      input.fail("expected exactly one path value") unless items.size == 1
      decode(items.first)
    end

    private def point(input : Input) : Vector::Point
      values = input.array
      input.fail("expected two coordinates") unless values.size == 2
      {values[0].number, values[1].number}
    end

    private def decode(shape : Input) : Vector::Path
      shape.only("v i o c")
      vertices = shape["v"].array.map { |v| point(v) }
      incoming = shape["i"].array.map { |v| point(v) }
      outgoing = shape["o"].array.map { |v| point(v) }
      shape.fail("path arrays must have equal nonzero length") unless !vertices.empty? && vertices.size == incoming.size && vertices.size == outgoing.size
      closed = shape["c"].boolean
      topology = {vertices.size, closed}
      shape.fail("path morph requires matching vertex count and closure") if @topology && @topology != topology
      @topology = topology
      Vector::Path.build do |builder|
        builder.move_to(*vertices[0])
        (closed ? vertices.size : vertices.size - 1).times do |index|
          next_index = (index + 1) % vertices.size
          a, b = vertices[index], vertices[next_index]
          o, i = outgoing[index], incoming[next_index]
          builder.curve_to(a[0] + o[0], a[1] + o[1], b[0] + i[0], b[1] + i[1], *b)
        end
        builder.close if closed
      end
    end

    def sample(time : Time::Span) : Vector::Path
      result = @track.sample(time)
      if previous = @last
        return previous if previous.same?(result) || previous.commands == result.commands
      end
      @last = result
    end
  end
end

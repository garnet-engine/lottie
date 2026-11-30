module Garnet::Lottie
  # Split axes remain ordinary scalar tracks, evaluated from the same clock.
  private class Position
    @combined : Property?
    @x : Property?
    @y : Property?

    def initialize(input : Input?, fps : Float64)
      input ||= Input.new(JSON.parse(%({"k":[0,0]})))
      split = input.optional("s").try(&.boolean) || false
      if split
        input.only("s x y ix nm mn hd")
        @x = Property.new(input["x"], 1, fps)
        @y = Property.new(input["y"], 1, fps)
      else
        # Preserve original locations and ownership while normalizing s:false.
        value = input.value.as_h? || input.fail("expected position object")
        normalized = value.dup
        normalized.delete("s")
        @combined = Property.new(Input.new(JSON::Any.new(normalized), input.location), 2, fps)
      end
    end

    def sample(time : Time::Span) : Array(Float64)
      if combined = @combined
        combined.sample(time)
      else
        [@x.not_nil!.sample(time)[0], @y.not_nil!.sample(time)[0]]
      end
    end
  end
end

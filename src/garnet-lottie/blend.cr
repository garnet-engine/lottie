module Garnet::Lottie
  private module Blend
    MODES = {
       0 => Graphics::BlendMode::Normal,
       1 => Graphics::BlendMode::Multiply,
       2 => Graphics::BlendMode::Screen,
       3 => Graphics::BlendMode::Overlay,
       4 => Graphics::BlendMode::Darken,
       5 => Graphics::BlendMode::Lighten,
       6 => Graphics::BlendMode::ColorDodge,
       7 => Graphics::BlendMode::ColorBurn,
       8 => Graphics::BlendMode::HardLight,
       9 => Graphics::BlendMode::SoftLight,
      10 => Graphics::BlendMode::Difference,
      11 => Graphics::BlendMode::Exclusion,
      12 => Graphics::BlendMode::Hue,
      13 => Graphics::BlendMode::Saturation,
      14 => Graphics::BlendMode::Color,
      15 => Graphics::BlendMode::Luminosity,
      16 => Graphics::BlendMode::Additive,
    }

    def self.parse(input : Input?) : Graphics::BlendMode
      return Graphics::BlendMode::Normal unless input
      code = input.integer
      MODES[code]? || input.fail("unsupported blend mode #{code}")
    end

    def self.wrap(drawing : Graphics::Drawing, mode : Graphics::BlendMode) : Graphics::Drawing
      return drawing if mode.normal?
      Graphics::Drawing.new([Graphics::BlendOp.new(drawing, mode).as(Graphics::DrawingOp)])
    end

    def self.srgb_to_linear(value : Float64) : Float32
      clamped = value.clamp(0.0, 1.0)
      (clamped <= 0.04045 ? clamped / 12.92 : ((clamped + 0.055) / 1.055) ** 2.4).to_f32
    end
  end
end

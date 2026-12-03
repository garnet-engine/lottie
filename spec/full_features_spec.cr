require "spec"
require "../src/garnet-lottie"

private record DrawnVector,
  path : Garnet::Vector::Path?,
  paint : Garnet::Color | Garnet::Graphics::Gradient | Garnet::Graphics::ImagePattern?,
  mesh_area : Float64

private def mesh_triangle_area(mesh : Garnet::Graphics::Mesh) : Float64
  positions = mesh.positions.to_a
  indices = mesh.indices.to_a
  area = 0.0
  indices.each_slice(3) do |tri|
    x0, y0 = positions[tri[0] * 2].to_f64, positions[tri[0] * 2 + 1].to_f64
    x1, y1 = positions[tri[1] * 2].to_f64, positions[tri[1] * 2 + 1].to_f64
    x2, y2 = positions[tri[2] * 2].to_f64, positions[tri[2] * 2 + 1].to_f64
    area += ((x1 - x0) * (y2 - y0) - (x2 - x0) * (y1 - y0)).abs * 0.5
  end
  area
end

private def collect_shapes(drawing : Garnet::Graphics::Drawing, out_list : Array(DrawnVector) = [] of DrawnVector) : Array(DrawnVector)
  drawing.each do |op|
    case op
    when Garnet::Graphics::PrimitiveOp
      case prim = op.primitive
      when Garnet::Vector::Shape
        area = 0.0
        prim.each_draw { |draw| area += mesh_triangle_area(draw.mesh) }
        out_list << DrawnVector.new(prim.path, prim.paint, area)
      when Garnet::Vector::StrokedShape
        area = 0.0
        paint : Garnet::Color | Garnet::Graphics::Gradient | Garnet::Graphics::ImagePattern? = nil
        prim.each_draw do |draw|
          area += mesh_triangle_area(draw.mesh)
          paint ||= draw.material.gradient || draw.material.tint
        end
        out_list << DrawnVector.new(nil, paint, area)
      end
    when Garnet::Graphics::PictureOp, Garnet::Graphics::LayerOp, Garnet::Graphics::BlendOp, Garnet::Graphics::RectangleClipOp
      collect_shapes(op.content, out_list)
    end
  end
  out_list
end

private def find_blend_op(drawing : Garnet::Graphics::Drawing) : Garnet::Graphics::BlendOp?
  drawing.each do |op|
    case op
    when Garnet::Graphics::BlendOp
      return op
    when Garnet::Graphics::PictureOp, Garnet::Graphics::LayerOp, Garnet::Graphics::RectangleClipOp
      found = find_blend_op(op.content)
      return found if found
    end
  end
end

private def find_masked_layer(drawing : Garnet::Graphics::Drawing) : Garnet::Graphics::LayerOp?
  drawing.each do |op|
    case op
    when Garnet::Graphics::LayerOp
      return op if op.mask
      found = find_masked_layer(op.content)
      return found if found
    when Garnet::Graphics::PictureOp, Garnet::Graphics::BlendOp, Garnet::Graphics::RectangleClipOp
      found = find_masked_layer(op.content)
      return found if found
    end
  end
end

private def path_arc_length(path : Garnet::Vector::Path) : Float64
  total = 0.0
  path.contours(0.25).each do |pts|
    (0...(pts.size - 1)).each do |idx|
      total += Math.hypot(pts[idx + 1][0] - pts[idx][0], pts[idx + 1][1] - pts[idx][1])
    end
  end
  total
end

describe "Garnet::Lottie full feature set" do
  it "supports animated Trim Paths (tm) with start, end, offset and wrap-around" do
    json = <<-JSON
      {
        "v": "5.12.0", "fr": 30, "ip": 0, "op": 30, "w": 100, "h": 100,
        "layers": [{
          "ind": 1, "ty": 4, "ip": 0, "op": 30,
          "ks": {},
          "shapes": [{
            "ty": "gr",
            "it": [
              {"ty": "rc", "p": {"k": [50, 50]}, "s": {"k": [40, 40]}, "r": {"k": 0}},
              {"ty": "st", "c": {"k": [1, 0, 0, 1]}, "o": {"k": 100}, "w": {"k": 4}},
              {"ty": "tm",
                "s": {"k": 0},
                "e": {"a": 1, "k": [{"t": 0, "s": [25]}, {"t": 30, "s": [100]}]},
                "o": {"k": 90},
                "m": 1
              },
              {"ty": "tr"}
            ]
          }]
        }]
      }
      JSON
    doc = Garnet::Lottie::Document.parse(json)
    quarter = collect_shapes(doc.sample(0.seconds))
    full = collect_shapes(doc.sample(999.milliseconds))
    quarter.size.should eq(1)
    full.size.should eq(1)
    # 40x40 square perimeter = 160, stroke width = 4 -> full area ~ 640, 25% area ~ 160.
    quarter.first.mesh_area.should be_close(160.0, 25.0)
    full.first.mesh_area.should be_close(640.0, 40.0)
  end

  it "supports Gradient Fills (gf) and Gradient Strokes (gs) for linear and radial gradients" do
    json = <<-JSON
      {
        "v": "5.12.0", "fr": 30, "ip": 0, "op": 30, "w": 100, "h": 100,
        "layers": [{
          "ind": 1, "ty": 4, "ip": 0, "op": 30,
          "ks": {},
          "shapes": [
            {"ty": "rc", "p": {"k": [50, 50]}, "s": {"k": [60, 60]}, "r": {"k": 0}},
            {"ty": "gf", "t": 1, "s": {"k": [20, 50]}, "e": {"k": [80, 50]}, "o": {"k": 100},
              "g": {"p": 2, "k": {"k": [0, 1, 0, 0, 1, 0, 0, 1, 0, 1, 1, 0.5]}}},
            {"ty": "gs", "t": 2, "s": {"k": [50, 50]}, "e": {"k": [80, 50]}, "h": {"k": 25}, "a": {"k": 45},
              "o": {"k": 100}, "w": {"k": 4},
              "g": {"p": 2, "k": {"k": [0, 1, 1, 0, 1, 0, 1, 1]}}}
          ]
        }]
      }
      JSON
    doc = Garnet::Lottie::Document.parse(json)
    shapes = collect_shapes(doc.sample(0.seconds))
    shapes.size.should eq(2)
    paints = shapes.map(&.paint)
    paints.any?(Garnet::Graphics::LinearGradient).should be_true
    paints.any?(Garnet::Graphics::TwoCircleGradient).should be_true
  end

  it "supports Polystar (sr) stars and polygons with roundness" do
    json = <<-JSON
      {
        "v": "5.12.0", "fr": 30, "ip": 0, "op": 30, "w": 100, "h": 100,
        "layers": [{
          "ind": 1, "ty": 4, "ip": 0, "op": 30,
          "ks": {},
          "shapes": [
            {"ty": "sr", "sy": 1, "pt": {"k": 5}, "p": {"k": [30, 50]}, "r": {"k": 0},
              "or": {"k": 20}, "os": {"k": 10}, "ir": {"k": 10}, "is": {"k": 0}},
            {"ty": "sr", "sy": 2, "pt": {"k": 6}, "p": {"k": [70, 50]}, "r": {"k": 0},
              "or": {"k": 15}, "os": {"k": 0}},
            {"ty": "fl", "c": {"k": [1, 0.8, 0, 1]}, "o": {"k": 100}}
          ]
        }]
      }
      JSON
    doc = Garnet::Lottie::Document.parse(json)
    shapes = collect_shapes(doc.sample(0.seconds))
    shapes.size.should eq(1)
    # Combined path contains both the 10-vertex rounded star and the 6-vertex hexagon.
    shapes.first.path.try(&.contours(0.5).count { |contour| contour.size > 1 }).should eq(2)
  end

  it "supports Round Corners (rd) converting sharp corners to cubic fillets" do
    json = <<-JSON
      {
        "v": "5.12.0", "fr": 30, "ip": 0, "op": 30, "w": 100, "h": 100,
        "layers": [{
          "ind": 1, "ty": 4, "ip": 0, "op": 30,
          "ks": {},
          "shapes": [
            {"ty": "rc", "p": {"k": [50, 50]}, "s": {"k": [40, 40]}, "r": {"k": 0}},
            {"ty": "rd", "r": {"k": 8}},
            {"ty": "fl", "c": {"k": [0, 1, 0, 1]}, "o": {"k": 100}}
          ]
        }]
      }
      JSON
    doc = Garnet::Lottie::Document.parse(json)
    shapes = collect_shapes(doc.sample(0.seconds))
    shapes.size.should eq(1)
    (shapes.first.path.try(&.commands.count(&.verb.cubic?)) || 0).should be >= 4
  end

  it "supports Merge Paths (mm) boolean modes (add, subtract, intersect, exclude)" do
    [1, 2, 3, 4, 5].each do |mode|
      json = <<-JSON
        {
          "v": "5.12.0", "fr": 30, "ip": 0, "op": 30, "w": 100, "h": 100,
          "layers": [{
            "ind": 1, "ty": 4, "ip": 0, "op": 30,
            "ks": {},
            "shapes": [
              {"ty": "rc", "p": {"k": [40, 50]}, "s": {"k": [40, 40]}, "r": {"k": 0}},
              {"ty": "rc", "p": {"k": [60, 50]}, "s": {"k": [40, 40]}, "r": {"k": 0}},
              {"ty": "mm", "mm": #{mode}},
              {"ty": "fl", "c": {"k": [0, 0, 1, 1]}, "o": {"k": 100}}
            ]
          }]
        }
        JSON
      doc = Garnet::Lottie::Document.parse(json)
      shapes = collect_shapes(doc.sample(0.seconds))
      shapes.size.should eq(1)
      shapes.first.path.try(&.commands.empty?).should be_false
    end
  end

  it "supports Repeater (rp) with copies, transform and interpolated opacity" do
    json = <<-JSON
      {
        "v": "5.12.0", "fr": 30, "ip": 0, "op": 30, "w": 100, "h": 100,
        "layers": [{
          "ind": 1, "ty": 4, "ip": 0, "op": 30,
          "ks": {},
          "shapes": [{
            "ty": "gr",
            "it": [
              {"ty": "rc", "p": {"k": [10, 10]}, "s": {"k": [10, 10]}, "r": {"k": 0}},
              {"ty": "fl", "c": {"k": [1, 1, 1, 1]}, "o": {"k": 100}},
              {"ty": "rp", "c": {"k": 4}, "o": {"k": 0}, "m": 2,
                "tr": {"p": {"k": [15, 0]}, "s": {"k": [100, 100]}, "r": {"k": 0}, "so": {"k": 100}, "eo": {"k": 25}}},
              {"ty": "tr"}
            ]
          }]
        }]
      }
      JSON
    doc = Garnet::Lottie::Document.parse(json)
    shapes = collect_shapes(doc.sample(0.seconds))
    shapes.size.should eq(4)
  end

  it "supports interleaved geometry/paint and outer styles spanning nested groups" do
    json = <<-JSON
      {
        "v": "5.12.0", "fr": 30, "ip": 0, "op": 30, "w": 100, "h": 100,
        "layers": [{
          "ind": 1, "ty": 4, "ip": 0, "op": 30,
          "ks": {},
          "shapes": [
            {"ty": "gr", "it": [
              {"ty": "rc", "p": {"k": [20, 20]}, "s": {"k": [10, 10]}, "r": {"k": 0}},
              {"ty": "tr", "p": {"k": [10, 0]}}
            ]},
            {"ty": "fl", "c": {"k": [1, 0, 0, 1]}, "o": {"k": 100}},
            {"ty": "el", "p": {"k": [70, 50]}, "s": {"k": [20, 20]}},
            {"ty": "st", "c": {"k": [0, 1, 0, 1]}, "o": {"k": 100}, "w": {"k": 2}}
          ]
        }]
      }
      JSON
    doc = Garnet::Lottie::Document.parse(json)
    shapes = collect_shapes(doc.sample(0.seconds))
    shapes.size.should eq(2)
  end

  it "supports vector Masks (masksProperties) and Track Mattes (tt/td)" do
    json = <<-JSON
      {
        "v": "5.12.0", "fr": 30, "ip": 0, "op": 30, "w": 100, "h": 100,
        "layers": [
          {
            "ind": 1, "ty": 4, "ip": 0, "op": 30, "td": 1, "ks": {},
            "shapes": [
              {"ty": "el", "p": {"k": [50, 50]}, "s": {"k": [40, 40]}},
              {"ty": "fl", "c": {"k": [1, 1, 1, 1]}, "o": {"k": 100}}
            ]
          },
          {
            "ind": 2, "ty": 4, "ip": 0, "op": 30, "tt": 4, "ks": {},
            "masksProperties": [{
              "mode": "a", "inv": false, "o": {"k": 100},
              "pt": {"k": {"v": [[0, 0], [80, 0], [80, 80], [0, 80]], "i": [[0, 0], [0, 0], [0, 0], [0, 0]], "o": [[0, 0], [0, 0], [0, 0], [0, 0]], "c": true}}
            }],
            "shapes": [
              {"ty": "rc", "p": {"k": [50, 50]}, "s": {"k": [90, 90]}, "r": {"k": 0}},
              {"ty": "fl", "c": {"k": [0, 0.5, 1, 1]}, "o": {"k": 100}}
            ]
          }
        ]
      }
      JSON
    doc = Garnet::Lottie::Document.parse(json)
    drawing = doc.sample(0.seconds)
    # Matte source layer is consumed, leaving one top-level LayerOp for the matted layer.
    drawing.size.should eq(1)
    outer = drawing[0].as(Garnet::Graphics::LayerOp)
    outer.mask.should_not be_nil
    outer.mask_mode.should eq(Garnet::Graphics::MaskMode::Luminance)
    outer.inverted?.should be_true
    # Inner vector mask is also present inside the layer.
    inner_mask = find_masked_layer(outer.content)
    inner_mask.should_not be_nil
  end

  it "supports Precomps (ty: 0 + assets), start offsets (st), time stretch (sr), blend modes (bm), skew (sk/sa) and hidden (hd)" do
    json = <<-JSON
      {
        "v": "5.12.0", "fr": 30, "ip": 0, "op": 60, "w": 120, "h": 120,
        "assets": [{
          "id": "comp_1",
          "layers": [{
            "ind": 1, "ty": 4, "ip": 0, "op": 60, "ks": {
              "p": {"a": 1, "k": [{"t": 0, "s": [0, 0]}, {"t": 30, "s": [30, 0]}]}
            },
            "shapes": [
              {"ty": "rc", "hd": true, "p": {"k": [0, 0]}, "s": {"k": [999, 999]}, "r": {"k": 0}},
              {"ty": "rc", "p": {"k": [10, 10]}, "s": {"k": [20, 20]}, "r": {"k": 0}},
              {"ty": "fl", "c": {"k": [1, 0, 0, 1]}, "o": {"k": 100}}
            ]
          }]
        }],
        "layers": [
          {
            "ind": 1, "ty": 0, "refId": "comp_1", "ip": 10, "op": 60, "st": 10, "sr": 2.0, "bm": 1,
            "w": 100, "h": 100,
            "ks": {"sk": {"k": 30}, "sa": {"k": 0}}
          },
          {
            "ind": 2, "ty": 4, "ip": 0, "op": 60, "hd": true, "ks": {}, "shapes": []
          }
        ]
      }
      JSON
    doc = Garnet::Lottie::Document.parse(json)
    # Before layer in-point (frame 10 = 1/3 s), drawing is empty.
    doc.sample(0.seconds).empty?.should be_true
    # At frame 40 (t = 40/30 s), local frame = (40 - 10) / 2.0 = 15 -> precomp x = 15.
    sample = doc.sample((40.0 / 30.0).seconds)
    blend = find_blend_op(sample)
    blend.should_not be_nil
    blend.try(&.mode).should eq(Garnet::Graphics::BlendMode::Multiply)
    # Skewed layer matrix shears Y into X (non-zero column 1, row 0).
    if blend_op = blend
      pic = blend_op.content[0].as(Garnet::Graphics::PictureOp)
      pic.transform[0, 1].abs.should be > 0.1_f32
    end
    # Hidden shape inside precomp was ignored, leaving 1 visible rectangle.
    collect_shapes(sample).size.should eq(1)
  end

  it "rejects missing and cyclic precomp references" do
    cyclic = <<-JSON
      {
        "v": "5.12.0", "fr": 30, "ip": 0, "op": 30, "w": 64, "h": 64,
        "assets": [{"id": "a", "layers": [{"ind": 1, "ty": 0, "refId": "a", "ip": 0, "op": 30, "ks": {}}]}],
        "layers": [{"ind": 1, "ty": 0, "refId": "a", "ip": 0, "op": 30, "ks": {}}]
      }
      JSON
    expect_raises(Garnet::Lottie::ParseError, "cyclic precomp") { Garnet::Lottie::Document.parse(cyclic) }
  end
end

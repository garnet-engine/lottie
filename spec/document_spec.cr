require "spec"
require "../src/garnet-lottie"

private def lottie_source(&block : JSON::Any ->) : String
  root = JSON.parse(File.read("#{__DIR__}/fixtures/translation.json"))
  yield root
  root.to_json
end

private def first_lottie_path(drawing : Garnet::Graphics::Drawing) : Garnet::Vector::Path
  drawing.each do |op|
    case op
    when Garnet::Graphics::PrimitiveOp
      return op.primitive.as(Garnet::Vector::Shape).path
    when Garnet::Graphics::PictureOp, Garnet::Graphics::LayerOp
      return first_lottie_path(op.content) unless op.content.empty?
    end
  end
  raise "No path in drawing"
end

private def lottie_mesh_positions(drawing : Garnet::Graphics::Drawing) : Array(Float32)
  positions = [] of Float32
  drawing.each do |op|
    case op
    when Garnet::Graphics::PrimitiveOp
      op.primitive.each_draw { |draw| positions.concat(draw.mesh.positions.to_a) }
    when Garnet::Graphics::PictureOp, Garnet::Graphics::LayerOp
      positions.concat(lottie_mesh_positions(op.content))
    end
  end
  positions
end

describe Garnet::Lottie do
  it "treats negative and all-zero dash patterns as solid strokes" do
    root = JSON.parse(File.read("#{__DIR__}/fixtures/dashes.json"))
    root["layers"][0]["shapes"][1].as_h.delete("d")
    solid = lottie_mesh_positions(Garnet::Lottie::Document.parse(root.to_json).sample(0.seconds))
    solid.empty?.should be_false
    [-1, 0].each do |length|
      root["layers"][0]["shapes"][1].as_h["d"] = JSON.parse(%([{"n":"d","v":{"k":#{length}}}]))
      lottie_mesh_positions(Garnet::Lottie::Document.parse(root.to_json).sample(0.seconds)).should eq(solid)
    end
  end

  it "loads and animates stroke dash patterns without mutating prior drawings" do
    document = Garnet::Lottie::Document.parse(File.read("#{__DIR__}/fixtures/dashes.json"))
    first = document.sample(0.seconds)
    middle = document.sample(500.milliseconds)
    middle.same?(first).should be_false
    middle[0].as(Garnet::Graphics::PictureOp).content.same?(first[0].as(Garnet::Graphics::PictureOp).content).should be_false
    document.sample(500.milliseconds)[0].as(Garnet::Graphics::PictureOp).content.same?(middle[0].as(Garnet::Graphics::PictureOp).content).should be_true
    document.sample(0.seconds).size.should eq(1)
  end

  it "reports malformed dash entries at their source locations" do
    [%([{"n":"unknown","v":{"k":4}}]), %([{"n":"g","v":{"k":4}}]), %([{"n":"o","v":{"k":1}},{"n":"o","v":{"k":2}}])].each do |pattern|
      root = JSON.parse(File.read("#{__DIR__}/fixtures/dashes.json"))
      root["layers"][0]["shapes"][1].as_h["d"] = JSON.parse(pattern)
      expect_raises(Garnet::Lottie::ParseError, ".shapes[1].d") { Garnet::Lottie::Document.parse(root.to_json) }
    end
  end

  it "samples split axes independently and composes parent transforms" do
    document = Garnet::Lottie::Document.parse(File.read("#{__DIR__}/fixtures/split.json"))
    first = document.sample(0.seconds)[1].as(Garnet::Graphics::PictureOp)
    middle = document.sample(500.milliseconds)[1].as(Garnet::Graphics::PictureOp)
    middle.transform.transform(0_f32, 0_f32).should eq({20_f32, 22_f32})
    middle.content.same?(first.content).should be_true
    document.sample(0.seconds)[1].as(Garnet::Graphics::PictureOp).transform.transform(0_f32, 0_f32).should eq({4_f32, 6_f32})
  end

  it "accepts explicit unsplit position flags" do
    source = lottie_source { |root| root["layers"][0]["ks"]["p"].as_h["s"] = JSON::Any.new(false) }
    Garnet::Lottie::Document.parse(source).sample(500.milliseconds).size.should eq(1)
  end

  it "rejects missing split axes, invalid flags and unsupported Z tracks" do
    [%({"s":true,"x":{"k":1}}), %({"s":1,"x":{"k":1},"y":{"k":2}}), %({"s":true,"x":{"k":1},"y":{"k":2},"z":{"k":0}})].each do |position|
      source = lottie_source { |root| root["layers"][0]["ks"].as_h["p"] = JSON.parse(position) }
      expect_raises(Garnet::Lottie::ParseError, ".ks.p") { Garnet::Lottie::Document.parse(source) }
    end
  end

  it "morphs paths deterministically with stable topology and reversible seeking" do
    document = Garnet::Lottie::Document.parse(File.read("#{__DIR__}/fixtures/morph.json"))
    first = first_lottie_path(document.sample(0.seconds))
    middle = first_lottie_path(document.sample(500.milliseconds))
    middle.commands.first.a[0].should be_close(16, 0.001)
    middle.commands[1].c[0].should be_close(40, 0.001)
    first_lottie_path(document.sample(0.seconds)).commands.should eq(first.commands)
    first.commands.first.a.should eq({8.0, 8.0})
  end

  it "holds path poses without recreating unchanged geometry" do
    root = JSON.parse(File.read("#{__DIR__}/fixtures/morph.json"))
    root["layers"][0]["shapes"][0]["ks"]["k"][0].as_h["h"] = JSON::Any.new(1_i64)
    document = Garnet::Lottie::Document.parse(root.to_json)
    first = first_lottie_path(document.sample(0.seconds))
    first_lottie_path(document.sample(500.milliseconds)).same?(first).should be_true
  end

  it "rejects incompatible path topology and discontinuous end values at load time" do
    ["v", "c"].each do |field|
      root = JSON.parse(File.read("#{__DIR__}/fixtures/morph.json"))
      shape = root["layers"][0]["shapes"][0]["ks"]["k"][1]["s"][0]
      if field == "c"
        shape.as_h[field] = JSON::Any.new(false)
      else
        shape[field].as_a.pop
      end
      expect_raises(Garnet::Lottie::ParseError, ".ks.k[1].s") { Garnet::Lottie::Document.parse(root.to_json) }
    end
    root = JSON.parse(File.read("#{__DIR__}/fixtures/morph.json"))
    root["layers"][0]["shapes"][0]["ks"]["k"][0]["e"][0]["v"][0].as_a[0] = JSON::Any.new(25_i64)
    expect_raises(Garnet::Lottie::ParseError, ".ks.k[0].e") { Garnet::Lottie::Document.parse(root.to_json) }
  end

  it "interpolates authored tangent offsets as well as vertices" do
    root = JSON.parse(File.read("#{__DIR__}/fixtures/morph.json"))
    frames = root["layers"][0]["shapes"][0]["ks"]["k"]
    frames[0]["s"][0]["o"].as_a[0] = JSON.parse("[0,-8]")
    frames[0]["e"][0]["o"].as_a[0] = JSON.parse("[0,-16]")
    frames[1]["s"][0]["o"].as_a[0] = JSON.parse("[0,-16]")
    document = Garnet::Lottie::Document.parse(root.to_json)
    control = first_lottie_path(document.sample(500.milliseconds)).commands[1].a
    control[0].should be_close(16.0, 1e-8)
    control[1].should be_close(4.0, 1e-8)
  end

  it "reports unsupported path overshoot and subnanosecond keyframes while loading" do
    root = JSON.parse(File.read("#{__DIR__}/fixtures/morph.json"))
    root["layers"][0]["shapes"][0]["ks"]["k"][0]["o"].as_h["y"] = JSON::Any.new(-1.0)
    expect_raises(Garnet::Lottie::ParseError, ".ks.k[0].o.y") { Garnet::Lottie::Document.parse(root.to_json) }
    root = JSON.parse(File.read("#{__DIR__}/fixtures/morph.json"))
    root["layers"][0]["shapes"][0]["ks"]["k"][1].as_h["t"] = JSON::Any.new(1e-12)
    expect_raises(Garnet::Lottie::ParseError, ".ks.k[1].t") { Garnet::Lottie::Document.parse(root.to_json) }
  end

  it "loads composition timing and samples retained translation in either direction" do
    document = Garnet::Lottie::Document.parse(File.read("#{__DIR__}/fixtures/translation.json"))
    document.duration.should eq(1.second)
    document.target.width.should eq(64)
    player = document.instantiate
    first = player.drawing[0].as(Garnet::Graphics::PictureOp)
    player.timeline.seek(500.milliseconds)
    middle = player.drawing[0].as(Garnet::Graphics::PictureOp)
    middle.transform.transform(0_f32, 0_f32)[0].should be_close(16, 0.001)
    middle.content.same?(first.content).should be_true
    player.timeline.seek(0.seconds)
    player.drawing[0].as(Garnet::Graphics::PictureOp).transform.transform(0_f32, 0_f32)[0].should eq(0)
  end

  it "loads from a content source and instantiates players" do
    bytes = File.read("#{__DIR__}/fixtures/translation.json").to_slice
    document = Garnet::Lottie::Document.load(Garnet::Content::MemorySource.new(bytes))
    document.duration.should eq(1.second)
    player = document.instantiate(:loop)
    player.paused?.should be_false
    document.instantiate(paused: true).paused?.should be_true
    expect_raises(Garnet::Lottie::ParseError, "byte limit") do
      Garnet::Lottie::Document.load(Garnet::Content::MemorySource.new(bytes), max_bytes: 16)
    end
    Garnet::Content::Importer.default?("lottie").should_not be_nil
  end

  it "reports unsupported shape features at their JSON location" do
    source = File.read("#{__DIR__}/fixtures/translation.json").sub("\"ty\":\"rc\"", "\"ty\":\"zz\"")
    expect_raises(Garnet::Lottie::ParseError, "$.layers[0].shapes[0].ty") { Garnet::Lottie::Document.parse(source) }
  end

  it "reuses a sampled drawing until the timeline changes" do
    player = Garnet::Lottie::Document.parse(lottie_source { }).instantiate
    player.drawing.same?(player.drawing).should be_true
    player.revision.should eq(0_u64)
    player.timeline.seek(500.milliseconds)
    middle = player.drawing
    player.revision.should eq(1_u64)
    player.drawing.same?(middle).should be_true
    player.revision.should eq(1_u64)
  end

  it "uses exclusive layer out points" do
    document = Garnet::Lottie::Document.parse(lottie_source { })
    document.sample(999.milliseconds).size.should eq(1)
    document.sample(1.second).empty?.should be_true
  end

  it "evaluates hold keyframes without interpolation" do
    source = lottie_source do |root|
      root["layers"][0]["ks"]["p"]["k"][0].as_h["h"] = JSON::Any.new(1_i64)
    end
    document = Garnet::Lottie::Document.parse(source)
    op = document.sample(500.milliseconds)[0].as(Garnet::Graphics::PictureOp)
    op.transform.transform(0_f32, 0_f32)[0].should eq(0)
  end

  it "applies parent transforms without inheriting parent opacity" do
    source = lottie_source do |root|
      parent = JSON.parse(%({"ind":2,"ty":3,"ip":0,"op":30,"ks":{"p":{"k":[5,7]},"o":{"k":0}}}))
      root["layers"][0].as_h["parent"] = JSON::Any.new(2_i64)
      root["layers"].as_a << parent
    end
    document = Garnet::Lottie::Document.parse(source)
    op = document.sample(500.milliseconds)[1].as(Garnet::Graphics::PictureOp)
    op.transform.transform(0_f32, 0_f32).should eq({21_f32, 7_f32})
    op.content[0].should be_a(Garnet::Graphics::PictureOp)
  end

  it "rejects missing parents and parent cycles" do
    [1_i64, 9_i64].each do |index|
      source = lottie_source { |root| root["layers"][0].as_h["parent"] = JSON::Any.new(index) }
      expect_raises(Garnet::Lottie::ParseError, "parent") { Garnet::Lottie::Document.parse(source) }
    end
  end

  it "rejects unsupported effects, expressions, spatial curves and 3D" do
    ["ef", "tt"].each do |key|
      source = lottie_source { |root| root["layers"][0].as_h[key] = JSON::Any.new([] of JSON::Any) }
      expect_raises(Garnet::Lottie::ParseError, "$.layers[0].#{key}") { Garnet::Lottie::Document.parse(source) }
    end
    source = lottie_source { |root| root["layers"][0]["ks"]["p"].as_h["x"] = JSON::Any.new("time") }
    expect_raises(Garnet::Lottie::ParseError, ".p.x") { Garnet::Lottie::Document.parse(source) }
    source = lottie_source { |root| root["layers"][0]["ks"]["p"]["k"][0].as_h["to"] = JSON.parse("[1,2]") }
    expect_raises(Garnet::Lottie::ParseError, ".to") { Garnet::Lottie::Document.parse(source) }
    source = lottie_source { |root| root["layers"][0].as_h["ddd"] = JSON::Any.new(1_i64) }
    expect_raises(Garnet::Lottie::ParseError, "3D") { Garnet::Lottie::Document.parse(source) }
  end

  it "bounds JSON bytes, nesting and item count" do
    source = lottie_source { }
    expect_raises(Garnet::Lottie::ParseError, "byte limit") { Garnet::Lottie::Document.parse(source, max_bytes: 10) }
    expect_raises(Garnet::Lottie::ParseError) { Garnet::Lottie::Document.parse(source, max_depth: 2) }
    expect_raises(ArgumentError, "limits must be positive") { Garnet::Lottie::Document.parse(source, max_depth: 0) }
    Garnet::Lottie::ParseError.new.should be_a(Garnet::Lottie::Error)
    Garnet::Lottie::Error.new.should be_a(Garnet::Error)
    expect_raises(Garnet::Lottie::ParseError, "item limit") { Garnet::Lottie::Document.parse(source, max_items: 2) }
  end

  it "rejects duplicate keyframe times and invalid composition dimensions" do
    source = lottie_source { |root| root["layers"][0]["ks"]["p"]["k"][1].as_h["t"] = JSON::Any.new(0_i64) }
    expect_raises(Garnet::Lottie::ParseError, "increase") { Garnet::Lottie::Document.parse(source) }
    [0_i64, 16385_i64].each do |width|
      source = lottie_source { |root| root.as_h["w"] = JSON::Any.new(width) }
      expect_raises(Garnet::Lottie::ParseError, "dimensions") { Garnet::Lottie::Document.parse(source) }
    end
  end

  it "rejects fractional layer identifiers instead of truncating them" do
    source = lottie_source { |root| root["layers"][0].as_h["ind"] = JSON::Any.new(1.5) }
    expect_raises(Garnet::Lottie::ParseError, "$.layers[0].ind") { Garnet::Lottie::Document.parse(source) }
  end

  it "reports invalid easing controls at their source location" do
    source = lottie_source { |root| root["layers"][0]["ks"]["p"]["k"][0]["o"].as_h["x"] = JSON::Any.new(2.0) }
    expect_raises(Garnet::Lottie::ParseError, ".o.x") { Garnet::Lottie::Document.parse(source) }
  end

  it "rejects non-boolean hidden flags and invalid hold flags" do
    source = lottie_source { |root| root["layers"][0].as_h["hd"] = JSON::Any.new(1_i64) }
    expect_raises(Garnet::Lottie::ParseError, ".hd") { Garnet::Lottie::Document.parse(source) }
    source = lottie_source { |root| root["layers"][0]["ks"]["p"]["k"][0].as_h["h"] = JSON::Any.new(2_i64) }
    expect_raises(Garnet::Lottie::ParseError, ".h") { Garnet::Lottie::Document.parse(source) }
  end

  it "rejects unrepresentable composition and keyframe time ranges" do
    source = lottie_source { |root| root.as_h["fr"] = JSON::Any.new(1e-20) }
    expect_raises(Garnet::Lottie::ParseError, "time range") { Garnet::Lottie::Document.parse(source) }
    source = lottie_source do |root|
      root.as_h["fr"] = JSON::Any.new(0.001)
      root["layers"][0]["ks"]["p"]["k"][1].as_h["t"] = JSON::Any.new(1e9)
    end
    expect_raises(Garnet::Lottie::ParseError, "time range") { Garnet::Lottie::Document.parse(source) }
  end

  it "clips evaluation to the composition interval even when layers extend beyond it" do
    source = lottie_source do |root|
      root["layers"][0].as_h["ip"] = JSON::Any.new(-30_i64)
      root["layers"][0].as_h["op"] = JSON::Any.new(60_i64)
    end
    document = Garnet::Lottie::Document.parse(source)
    document.sample(-1.nanosecond).empty?.should be_true
    document.sample(1.second).empty?.should be_true
  end

  it "rejects durations whose ping-pong cycle would overflow" do
    source = lottie_source do |root|
      root.as_h["fr"] = JSON::Any.new(0.1)
      root.as_h["op"] = JSON::Any.new(6e8)
    end
    expect_raises(Garnet::Lottie::ParseError, "time range") { Garnet::Lottie::Document.parse(source) }
  end
end

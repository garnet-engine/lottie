require "spec"
require "../src/garnet-lottie"

describe Garnet::Lottie::Player do
  it "starts unpaused and shares pause, resume, seek and Time::Span advance" do
    document = Garnet::Lottie::Document.parse(File.read("#{__DIR__}/fixtures/translation.json"))
    player = document.instantiate
    player.paused?.should be_false
    player.advance(250.milliseconds)
    player.time.should eq(250.milliseconds)
    player.pause
    player.paused?.should be_true
    player.advance(250.milliseconds)
    player.time.should eq(250.milliseconds)
    player.resume
    player.seek(100.milliseconds)
    player.time.should eq(100.milliseconds)
    player.advance(player.duration)
    player.finished?.should be_true
    player.paused?.should be_false
    player.play
    player.time.should eq(Time::Span.zero)
    player.advance(0.5_f32)
    player.time.should eq(500.milliseconds)
    Garnet::Lottie::Player.new(document, :loop, paused: true).paused?.should be_true
  end
end

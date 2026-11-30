require "../src/garnet-lottie"

# Headless evaluation: no renderer, device, window or ECS is required.
source = ARGV[0]? || "#{__DIR__}/../spec/fixtures/translation.json"
document = Garnet::Lottie::Document.parse(File.read(source))
player = document.instantiate(:loop)
player.timeline.play

4.times do
  player.timeline.advance(250.milliseconds)
  drawing = player.drawing.get
  puts "time=#{player.timeline.time.get.total_seconds}s operations=#{drawing.size}"
  # In a host's frame loop: renderer.render(player.drawing, document.target)
end

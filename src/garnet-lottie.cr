require "json"
require "garnet-content"
require "garnet-vector"
require "garnet-animation"
require "garnet-graphics-signals"
require "./garnet-lottie/*"

# Lottie files are plain `.json`, so the default claims no extension: track
# them with `AssetDatabase#track(path, "lottie")`.
Garnet::Content::Importer.register(
  Garnet::Content::Importer.loader("lottie", Array(String).new, Garnet::Lottie::Document))

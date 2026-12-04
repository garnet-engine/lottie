# Garnet Lottie

`garnet-lottie` evaluates a bounded Lottie JSON profile into ordinary retained
Garnet vector drawings. It uses `garnet-animation` for timing and
`garnet-graphics` for drawings and rendering. Parsing does not initialize a
native evaluator or renderer.

```crystal
require "garnet-lottie"

document = Garnet::Lottie::Document.parse(File.read("animation.json"))
player = document.instantiate(:loop)
player.timeline.play
player.timeline.advance(delta_time)
texture = player.render(renderer, document.target)

# Explicit evaluation without a player:
drawing = document.sample(500.milliseconds)
```

`Document.load(source)` reads a `Garnet::Content::Source` with the same
limits as `parse` (reading at most `max_bytes` plus one byte).
`Document#instantiate(mode, paused:)` creates a `Player`, matching the Spine,
Effekseer and model assets; `Document#player` is deprecated in its favour.
Requiring the shard registers a default `"lottie"` importer
(`Garnet::Content::Importer.defaults`). Lottie files are plain `.json`, so it
claims no extension: track them with `database.track(path, "lottie")`.

`Player#drawing` is pull-based: it resamples the document only when the
timeline's `revision` moved, and `Player#revision` increments when the drawing
changes, so hosts can skip republishing. `Player#render` reuses the previous
texture while the revision, renderer, target size and sample count match.

Players expose the existing timeline's seek, pause, once, loop and ping-pong
controls. Backward seeks sample deterministically. Time is relative to the
composition's in point. Layer intervals are
half-open, so sampling the out point produces an empty drawing. Parenting
inherits transforms, not opacity. Documents/players are owner-thread objects;
returned drawings are immutable. Multiple players may share a document's
bounded last-pose caches; interleaving them can cause additional extraction.

## Supported profile

- Layer types: Shape (`ty: 4`), Null (`ty: 3`), Solid (`ty: 1`) and Precomposition (`ty: 0` referencing `assets` with optional `w`/`h` clipping and `tm` time remapping), plus layer parenting, start offsets (`st`), time stretching (`sr`), blend modes (`bm`) and hidden layers/shapes (`hd: true`).
- Animated position (combined or split X/Y), anchor, scale, rotation, skew (`sk`/`sa`) and group/layer opacity.
- Geometry: static and animated Bézier paths (`sh`), rectangles / rounded rectangles (`rc`), ellipses (`el`), Polystars (`sr` stars and polygons with outer/inner roundness), and forward/reversed direction (`d: 1`/`d: 3`).
- Paints: solid fills (`fl`), solid strokes (`st`), linear and radial/focal gradient fills (`gf`) and gradient strokes (`gs`) with animated RGB + alpha stops, nonzero/even-odd fill rules, stroke caps/joins/miter, animated dash/gap patterns, and paint/group/layer blend modes (`bm`).
- Shape modifiers: Trim Paths (`tm` simultaneous and individual with animated start/end/offset), Round Corners (`rd`), Merge Paths (`mm` merge/add/subtract/intersect/exclude), and Repeater (`rp` copies/offset/composite/transform/start-end opacity), plus interleaved geometry/paint scopes and outer styles spanning nested groups.
- Composition masking: animated vector masks (`masksProperties` add/subtract/intersect/invert) and Track Mattes (`tt`/`td`/`tp` alpha, alpha-inverted, luma and luma-inverted).
- Static/animated scalar, vector, variable-length gradient and color properties with hold and per-component Bézier easing. RGB channels convert from sRGB to Garnet linear color.
- Retained geometry across transform changes; unchanged timeline reads reuse the signal snapshot and retained renderer output.

Unsupported rendering data (such as 3D layers `ddd: 1`, layer effects `ef`, expressions, auto-orientation, spatial tangents, cyclic precomps or malformed/non-boolean flags) raises `ParseError` with a JSON location. `ParseError` subclasses `Lottie::Error < Garnet::Error`; nonpositive parse limits raise `ArgumentError`. Keyframe times must strictly increase. Descriptive fields are accepted only where explicitly listed by the parser.

Stroke dash entries must alternate `d`/`g`, beginning with a dash; one optional
`o` offset may appear at the end. Values use ordinary scalar tracks. Odd patterns
repeat with alternating roles through the shared vector stroke implementation.
Negative patterns and patterns whose total length is zero render as solid strokes.

Animated paths use the existing vector morph primitive and immutable animation
tracks. Vertex order, vertex count and open/closed state must match across all
keyframes and legacy end values; no automatic topology matching is performed.
Vertices and their incoming/outgoing tangent offsets interpolate together.
Linear, hold and bounded Bézier easing are supported; path easing with Y controls
outside 0..1 is rejected at loading. Path keyframes use one shape per `s`/`e`
array, strictly increasing times at nanosecond precision, and continuous legacy
end values. Repeated hold poses reuse the same path and retained drawing.

Parsing defaults to 1 MiB, nesting depth 64 and 20,000 JSON values, with positive
integer dimensions up to 16384. Numbers must be finite and within 1e9. Limits
can be lowered using `max_bytes`, `max_depth` and `max_items`. The loader
performs no external resource access. Parsed keyframe times must fit the
timeline's signed nanosecond range; oversized frame/time conversions are
rejected during loading. Composition duration must be at least one nanosecond
and at most 4e9 seconds to leave room for a doubled ping-pong cycle. Sampling
outside the composition interval yields an empty drawing, even if a layer's
declared interval extends further.

## Validation and evaluator choice

The [evaluator experiment](../docs/experiments/lottie/evaluator.md) records a
passing public-API extraction probe against pinned ThorVG source and the
decision to use Crystal for this bounded profile. ThorVG is not a Garnet runtime
dependency. Its CPU renderer generates independent test captures only.

Validation passes: 206 workspace unit examples (27 in this shard), and 52 shared
integration examples each on GL, GLES, Metal and Vulkan. Fixtures cover
translation, reverse seeking, retained geometry/output, parenting, stacking,
even-odd paths, strokes, rounded rectangles, ellipses, nonuniform transforms,
asymmetric easing, path morphing and isolated opacity. Morph fixtures also
check that changing geometry preserves prior rendered output. Independent reference interiors match
at 64×64 and 128×128; rasterizer-specific antialiased edge coverage is excluded.
One pinned ThorVG group-opacity discrepancy is documented and retained as a
capture; Garnet's atomic opacity follows the specification and a separate
analytic regression. This evidence establishes the declared subset, not full
Lottie/Bodymovin compatibility.

From this directory, run `shards install`, `crystal spec`, and
`crystal run examples/sample.cr` for headless sampling. From the workspace root,
run `scripts/check-composition unit` and sequential `gl`, `gles`, `metal`,
`vulkan` modes for integration. Reference regeneration and checksum verification
are documented in the experiment report.

For manual publication and scheduled ECS playback, see the optional [lottie scene adapter](../lottie-scene/README.md).

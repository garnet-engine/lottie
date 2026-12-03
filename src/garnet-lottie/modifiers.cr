module Garnet::Lottie
  private module PathModifiers
    ROUND_KAPPA = 0.551915024494

    # Reverses contour winding when a Lottie shape specifies `d == 3`.
    def self.reverse_path(path : Vector::Path) : Vector::Path
      contours = path.contours(0.25)
      Vector::Path.build do |builder|
        contours.each do |pts|
          next if pts.size < 2
          closed = pts.size > 2 && points_close?(pts.first, pts.last)
          verts = closed ? pts[0...-1] : pts
          reversed = verts.reverse
          builder.move_to(reversed[0][0], reversed[0][1])
          (1...reversed.size).each { |idx| builder.line_to(reversed[idx][0], reversed[idx][1]) }
          builder.close if closed
        end
      end
    end

    # Builds a Lottie Polystar (`sr`) path for Star (`star_type == 1`) or Polygon (`star_type == 2`).
    def self.polystar(star_type : Int32, points : Float64, pos_x : Float64, pos_y : Float64,
                      rotation_deg : Float64, outer_radius : Float64, outer_round : Float64,
                      inner_radius : Float64, inner_round : Float64, direction : Int32) : Vector::Path
      count = points.floor.to_i.clamp(3, 256)
      return Vector::Path.new([] of Vector::Command) if outer_radius <= 0.0
      if star_type == 1
        build_star(count, pos_x, pos_y, rotation_deg, outer_radius, outer_round, inner_radius, inner_round, direction)
      else
        build_polygon(count, pos_x, pos_y, rotation_deg, outer_radius, outer_round, direction)
      end
    end

    private def self.build_polygon(count : Int32, pos_x : Float64, pos_y : Float64,
                                   rotation_deg : Float64, outer_radius : Float64,
                                   outer_round : Float64, direction : Int32) : Vector::Path
      step = (2.0 * ::Math::PI / count) * (direction == 3 ? -1.0 : 1.0)
      start_angle = (rotation_deg - 90.0) * ::Math::PI / 180.0
      roundness = outer_round / 100.0
      verts = Array(Vector::Point).new(count) do |idx|
        angle = start_angle + step * idx
        {pos_x + ::Math.cos(angle) * outer_radius, pos_y + ::Math.sin(angle) * outer_radius}
      end
      emit_polystar_verts(verts, Array.new(count, outer_radius), Array.new(count, roundness), step)
    end

    private def self.build_star(count : Int32, pos_x : Float64, pos_y : Float64,
                                rotation_deg : Float64, outer_radius : Float64, outer_round : Float64,
                                inner_radius : Float64, inner_round : Float64, direction : Int32) : Vector::Path
      total = count * 2
      step = (2.0 * ::Math::PI / total) * (direction == 3 ? -1.0 : 1.0)
      start_angle = (rotation_deg - 90.0) * ::Math::PI / 180.0
      verts = Array(Vector::Point).new(total)
      radii = Array(Float64).new(total)
      rounds = Array(Float64).new(total)
      total.times do |idx|
        angle = start_angle + step * idx
        is_outer = idx.even?
        rad = is_outer ? outer_radius : inner_radius
        verts << {pos_x + ::Math.cos(angle) * rad, pos_y + ::Math.sin(angle) * rad}
        radii << rad
        rounds << (is_outer ? outer_round : inner_round) / 100.0
      end
      emit_polystar_verts(verts, radii, rounds, step)
    end

    private def self.emit_polystar_verts(verts : Array(Vector::Point), radii : Array(Float64),
                                         rounds : Array(Float64), step : Float64) : Vector::Path
      total = verts.size
      tangent_scale = 0.25 * step.abs
      has_round = rounds.any? { |val| val.abs > 1e-6 }
      Vector::Path.build do |builder|
        builder.move_to(verts[0][0], verts[0][1])
        total.times do |idx|
          next_idx = (idx + 1) % total
          curr = verts[idx]
          nxt = verts[next_idx]
          if has_round
            prev = verts[(idx - 1 + total) % total]
            after = verts[(next_idx + 1) % total]
            out_t = polystar_tangent(prev, curr, nxt, radii[idx] * rounds[idx] * tangent_scale)
            in_t = polystar_tangent(after, nxt, curr, radii[next_idx] * rounds[next_idx] * tangent_scale)
            builder.curve_to(curr[0] + out_t[0], curr[1] + out_t[1], nxt[0] + in_t[0], nxt[1] + in_t[1], nxt[0], nxt[1])
          else
            builder.line_to(nxt[0], nxt[1])
          end
        end
        builder.close
      end
    end

    private def self.polystar_tangent(before : Vector::Point, vertex : Vector::Point,
                                      towards : Vector::Point, length : Float64) : Vector::Point
      return {0.0, 0.0} if length.abs <= 1e-9
      dx = towards[0] - before[0]
      dy = towards[1] - before[1]
      dist = ::Math.hypot(dx, dy)
      return {0.0, 0.0} if dist <= 1e-9
      {dx / dist * length, dy / dist * length}
    end

    # Rounds sharp corners of *path* by *radius* (Lottie `rd` modifier).
    def self.round_corners(path : Vector::Path, radius : Float64) : Vector::Path
      return path if radius <= 1e-6
      contours = path.contours(0.5)
      Vector::Path.build do |builder|
        contours.each do |pts|
          next if pts.size < 2
          round_contour(builder, pts, radius)
        end
      end
    end

    private def self.round_contour(builder : Vector::Path::Builder, pts : Array(Vector::Point), radius : Float64) : Nil
      closed = pts.size > 2 && points_close?(pts.first, pts.last)
      raw = closed ? pts[0...-1] : pts
      verts = dedup_vertices(raw, closed)
      if verts.size < 3
        return if verts.empty?
        builder.move_to(verts[0][0], verts[0][1])
        (1...verts.size).each { |idx| builder.line_to(verts[idx][0], verts[idx][1]) }
        builder.close if closed
        return
      end

      if closed
        round_closed_contour(builder, verts, radius)
      else
        round_open_contour(builder, verts, radius)
      end
    end

    private def self.dedup_vertices(raw : Array(Vector::Point), closed : Bool) : Array(Vector::Point)
      verts = [] of Vector::Point
      raw.each do |vertex|
        verts << vertex if verts.empty? || !points_close?(verts.last, vertex)
      end
      verts.pop if closed && verts.size > 1 && points_close?(verts.first, verts.last)
      verts
    end

    private def self.round_closed_contour(builder : Vector::Path::Builder, verts : Array(Vector::Point),
                                          radius : Float64) : Nil
      count = verts.size
      count.times do |idx|
        prev = verts[(idx - 1 + count) % count]
        curr = verts[idx]
        nxt = verts[(idx + 1) % count]
        fillet_a, fillet_b = corner_fillet(prev, curr, nxt, radius)
        if idx == 0
          builder.move_to(fillet_a[0], fillet_a[1])
        else
          builder.line_to(fillet_a[0], fillet_a[1])
        end
        emit_fillet_curve(builder, fillet_a, curr, fillet_b)
      end
      builder.close
    end

    private def self.round_open_contour(builder : Vector::Path::Builder, verts : Array(Vector::Point),
                                        radius : Float64) : Nil
      builder.move_to(verts[0][0], verts[0][1])
      (1...(verts.size - 1)).each do |idx|
        fillet_a, fillet_b = corner_fillet(verts[idx - 1], verts[idx], verts[idx + 1], radius)
        builder.line_to(fillet_a[0], fillet_a[1])
        emit_fillet_curve(builder, fillet_a, verts[idx], fillet_b)
      end
      last = verts.last
      builder.line_to(last[0], last[1])
    end

    private def self.corner_fillet(prev : Vector::Point, curr : Vector::Point,
                                   nxt : Vector::Point, radius : Float64) : Tuple(Vector::Point, Vector::Point)
      d1 = segment_length(prev, curr)
      d2 = segment_length(curr, nxt)
      return {curr, curr} if d1 <= 1e-9 || d2 <= 1e-9
      inset = {radius, d1 * 0.5, d2 * 0.5}.min
      t1 = inset / d1
      t2 = inset / d2
      fillet_a = {curr[0] + (prev[0] - curr[0]) * t1, curr[1] + (prev[1] - curr[1]) * t1}
      fillet_b = {curr[0] + (nxt[0] - curr[0]) * t2, curr[1] + (nxt[1] - curr[1]) * t2}
      {fillet_a, fillet_b}
    end

    private def self.emit_fillet_curve(builder : Vector::Path::Builder, fillet_a : Vector::Point,
                                       corner : Vector::Point, fillet_b : Vector::Point) : Nil
      return if points_close?(fillet_a, fillet_b)
      c1 = {fillet_a[0] + (corner[0] - fillet_a[0]) * ROUND_KAPPA, fillet_a[1] + (corner[1] - fillet_a[1]) * ROUND_KAPPA}
      c2 = {fillet_b[0] + (corner[0] - fillet_b[0]) * ROUND_KAPPA, fillet_b[1] + (corner[1] - fillet_b[1]) * ROUND_KAPPA}
      builder.curve_to(c1[0], c1[1], c2[0], c2[1], fillet_b[0], fillet_b[1])
    end

    # Trims *paths* by arc-length percentages (Lottie `tm` modifier).
    def self.trim_paths(paths : Array(Vector::Path), start_pct : Float64, end_pct : Float64,
                        offset_deg : Float64, simultaneously : Bool) : Array(Vector::Path)
      low = start_pct.clamp(0.0, 100.0) / 100.0
      high = end_pct.clamp(0.0, 100.0) / 100.0
      low, high = high, low if low > high
      return [] of Vector::Path if (high - low) <= 1e-9
      return paths if (high - low) >= 1.0 - 1e-9

      intervals = trim_intervals(low, high, offset_deg)
      if simultaneously
        paths.compact_map { |path| trim_single_path(path, intervals) }
      else
        trim_individual_paths(paths, intervals)
      end
    end

    private def self.trim_intervals(low : Float64, high : Float64, offset_deg : Float64) : Array(Tuple(Float64, Float64))
      shift = (offset_deg / 360.0) % 1.0
      shift += 1.0 if shift < 0.0
      start_t = (low + shift) % 1.0
      end_t = (high + shift) % 1.0
      if start_t < end_t
        [{start_t, end_t}]
      else
        result = [] of Tuple(Float64, Float64)
        result << {start_t, 1.0} if 1.0 - start_t > 1e-9
        result << {0.0, end_t} if end_t > 1e-9
        result
      end
    end

    private def self.trim_single_path(path : Vector::Path,
                                      intervals : Array(Tuple(Float64, Float64))) : Vector::Path?
      contours = path.contours(0.25)
      return if contours.empty?
      built = Vector::Path.build do |builder|
        contours.each do |pts|
          total_len = polyline_length(pts)
          next if total_len <= 1e-9
          intervals.each do |range|
            emit_polyline_slice(builder, pts, range[0] * total_len, range[1] * total_len)
          end
        end
      end
      built.commands.empty? ? nil : built
    end

    private def self.trim_individual_paths(paths : Array(Vector::Path),
                                           intervals : Array(Tuple(Float64, Float64))) : Array(Vector::Path)
      all_contours = paths.flat_map(&.contours(0.25))
      lengths = all_contours.map { |pts| polyline_length(pts) }
      grand_total = lengths.sum
      return [] of Vector::Path if grand_total <= 1e-9

      built = Vector::Path.build do |builder|
        cursor = 0.0
        all_contours.each_with_index do |pts, idx|
          seg_total = lengths[idx]
          if seg_total > 1e-9
            c_start = cursor
            c_end = cursor + seg_total
            intervals.each do |range|
              ov_start = {c_start, range[0] * grand_total}.max
              ov_end = {c_end, range[1] * grand_total}.min
              if ov_end - ov_start > 1e-9
                emit_polyline_slice(builder, pts, ov_start - c_start, ov_end - c_start)
              end
            end
          end
          cursor += seg_total
        end
      end
      built.commands.empty? ? [] of Vector::Path : [built]
    end

    private def self.emit_polyline_slice(builder : Vector::Path::Builder, pts : Array(Vector::Point),
                                         dist_start : Float64, dist_end : Float64) : Nil
      return if dist_end <= dist_start + 1e-9 || pts.size < 2
      accum = 0.0
      started = false
      (0...(pts.size - 1)).each do |idx|
        from = pts[idx]
        to = pts[idx + 1]
        seg = segment_length(from, to)
        next if seg <= 1e-12
        seg_end = accum + seg
        if seg_end >= dist_start && accum <= dist_end
          t0 = ((dist_start - accum) / seg).clamp(0.0, 1.0)
          t1 = ((dist_end - accum) / seg).clamp(0.0, 1.0)
          p0 = lerp_point(from, to, t0)
          p1 = lerp_point(from, to, t1)
          unless started
            builder.move_to(p0[0], p0[1])
            started = true
          end
          builder.line_to(p1[0], p1[1])
        end
        accum = seg_end
        break if accum >= dist_end
      end
    end

    # Combines *paths* using Lottie Merge Paths (`mm`) modes:
    # 1 = Merge, 2 = Add (Union), 3 = Subtract, 4 = Intersect, 5 = Exclude (XOR).
    def self.merge_paths(paths : Array(Vector::Path), mode : Int32) : Array(Vector::Path)
      return paths if paths.size <= 1
      if mode == 1
        return [Vector::Path.new(paths.flat_map(&.commands))]
      end
      accum = path_to_polygons(paths.first)
      (1...paths.size).each do |idx|
        other = path_to_polygons(paths[idx])
        accum = boolean_polygons(accum, other, mode)
      end
      merged = polygons_to_path(accum)
      merged.commands.empty? ? [] of Vector::Path : [merged]
    end

    private def self.path_to_polygons(path : Vector::Path) : Array(Array(Vector::Point))
      result = [] of Array(Vector::Point)
      path.contours(0.5).each do |pts|
        raw = (pts.size > 2 && points_close?(pts.first, pts.last)) ? pts[0...-1] : pts
        verts = dedup_vertices(raw, true)
        next if verts.size < 3
        # Ensure counter-clockwise orientation for consistent boolean classification.
        verts = verts.reverse if signed_area(verts) < 0.0
        result << verts
      end
      result
    end

    private def self.polygons_to_path(polys : Array(Array(Vector::Point))) : Vector::Path
      Vector::Path.build do |builder|
        polys.each do |verts|
          next if verts.size < 3
          builder.move_to(verts[0][0], verts[0][1])
          (1...verts.size).each { |idx| builder.line_to(verts[idx][0], verts[idx][1]) }
          builder.close
        end
      end
    end

    private def self.boolean_polygons(poly_a : Array(Array(Vector::Point)),
                                      poly_b : Array(Array(Vector::Point)),
                                      mode : Int32) : Array(Array(Vector::Point))
      edges_a = split_polygon_edges(poly_a, poly_b)
      edges_b = split_polygon_edges(poly_b, poly_a)
      kept = [] of Tuple(Vector::Point, Vector::Point)

      edges_a.each do |edge|
        inside = point_in_polygons?(midpoint(edge[0], edge[1]), poly_b)
        classify_edge(edge, inside, true, mode, kept)
      end
      edges_b.each do |edge|
        inside = point_in_polygons?(midpoint(edge[0], edge[1]), poly_a)
        classify_edge(edge, inside, false, mode, kept)
      end
      chain_edges_to_loops(kept)
    end

    private def self.classify_edge(edge : Tuple(Vector::Point, Vector::Point), inside_other : Bool,
                                   from_a : Bool, mode : Int32,
                                   kept : Array(Tuple(Vector::Point, Vector::Point))) : Nil
      case mode
      when 2 # Union
        kept << edge unless inside_other
      when 3 # Subtract (A - B)
        if from_a
          kept << edge unless inside_other
        elsif inside_other
          kept << {edge[1], edge[0]}
        end
      when 4 # Intersect
        kept << edge if inside_other
      when 5 # Exclude (XOR)
        kept << (inside_other ? {edge[1], edge[0]} : edge)
      end
    end

    private def self.split_polygon_edges(subject : Array(Array(Vector::Point)),
                                         clipper : Array(Array(Vector::Point))) : Array(Tuple(Vector::Point, Vector::Point))
      clip_segs = collect_segments(clipper)
      result = [] of Tuple(Vector::Point, Vector::Point)
      collect_segments(subject).each do |seg|
        cuts = [0.0, 1.0]
        clip_segs.each do |other|
          if param = segment_intersection_t(seg[0], seg[1], other[0], other[1])
            cuts << param if param > 1e-6 && param < 1.0 - 1e-6
          end
        end
        cuts.sort!
        (0...(cuts.size - 1)).each do |idx|
          next if cuts[idx + 1] - cuts[idx] <= 1e-6
          result << {lerp_point(seg[0], seg[1], cuts[idx]), lerp_point(seg[0], seg[1], cuts[idx + 1])}
        end
      end
      result
    end

    private def self.collect_segments(polys : Array(Array(Vector::Point))) : Array(Tuple(Vector::Point, Vector::Point))
      segs = [] of Tuple(Vector::Point, Vector::Point)
      polys.each do |verts|
        count = verts.size
        count.times { |idx| segs << {verts[idx], verts[(idx + 1) % count]} }
      end
      segs
    end

    private def self.segment_intersection_t(p1 : Vector::Point, p2 : Vector::Point,
                                            p3 : Vector::Point, p4 : Vector::Point) : Float64?
      dx1 = p2[0] - p1[0]
      dy1 = p2[1] - p1[1]
      dx2 = p4[0] - p3[0]
      dy2 = p4[1] - p3[1]
      denom = dx1 * dy2 - dy1 * dx2
      return if denom.abs <= 1e-10
      t = ((p3[0] - p1[0]) * dy2 - (p3[1] - p1[1]) * dx2) / denom
      u = ((p3[0] - p1[0]) * dy1 - (p3[1] - p1[1]) * dx1) / denom
      return unless t >= 0.0 && t <= 1.0 && u >= 0.0 && u <= 1.0
      t
    end

    private def self.chain_edges_to_loops(edges : Array(Tuple(Vector::Point, Vector::Point))) : Array(Array(Vector::Point))
      used = Array.new(edges.size, false)
      loops = [] of Array(Vector::Point)
      edges.each_with_index do |edge, start_idx|
        next if used[start_idx]
        used[start_idx] = true
        loop_pts = [edge[0], edge[1]]
        loop do
          break if points_close?(loop_pts.last, loop_pts.first, 1e-3)
          next_idx = find_next_edge(edges, used, loop_pts.last)
          break unless next_idx
          used[next_idx] = true
          loop_pts << edges[next_idx][1]
        end
        loop_pts.pop if loop_pts.size > 2 && points_close?(loop_pts.last, loop_pts.first, 1e-3)
        loops << loop_pts if loop_pts.size >= 3
      end
      loops
    end

    private def self.find_next_edge(edges : Array(Tuple(Vector::Point, Vector::Point)),
                                    used : Array(Bool), current : Vector::Point) : Int32?
      best_idx : Int32? = nil
      best_dist = 1e-2
      edges.each_with_index do |candidate, idx|
        next if used[idx]
        dist = segment_length(current, candidate[0])
        if dist < best_dist
          best_dist = dist
          best_idx = idx
        end
      end
      best_idx
    end

    private def self.point_in_polygons?(pt : Vector::Point, polys : Array(Array(Vector::Point))) : Bool
      inside = false
      polys.each do |verts|
        inside = !inside if point_in_polygon?(pt, verts)
      end
      inside
    end

    private def self.point_in_polygon?(pt : Vector::Point, verts : Array(Vector::Point)) : Bool
      inside = false
      px, py = pt
      count = verts.size
      prev_idx = count - 1
      count.times do |idx|
        xi, yi = verts[idx]
        xj, yj = verts[prev_idx]
        if ((yi > py) != (yj > py)) && (px < (xj - xi) * (py - yi) / (yj - yi) + xi)
          inside = !inside
        end
        prev_idx = idx
      end
      inside
    end

    private def self.signed_area(verts : Array(Vector::Point)) : Float64
      area = 0.0
      count = verts.size
      count.times do |idx|
        nxt = (idx + 1) % count
        area += verts[idx][0] * verts[nxt][1] - verts[nxt][0] * verts[idx][1]
      end
      area * 0.5
    end

    private def self.polyline_length(pts : Array(Vector::Point)) : Float64
      total = 0.0
      (0...(pts.size - 1)).each { |idx| total += segment_length(pts[idx], pts[idx + 1]) }
      total
    end

    private def self.segment_length(from : Vector::Point, to : Vector::Point) : Float64
      ::Math.hypot(to[0] - from[0], to[1] - from[1])
    end

    private def self.midpoint(from : Vector::Point, to : Vector::Point) : Vector::Point
      {(from[0] + to[0]) * 0.5, (from[1] + to[1]) * 0.5}
    end

    private def self.lerp_point(from : Vector::Point, to : Vector::Point, weight : Float64) : Vector::Point
      {from[0] + (to[0] - from[0]) * weight, from[1] + (to[1] - from[1]) * weight}
    end

    private def self.points_close?(first : Vector::Point, second : Vector::Point, eps : Float64 = 1e-6) : Bool
      (first[0] - second[0]).abs <= eps && (first[1] - second[1]).abs <= eps
    end
  end
end

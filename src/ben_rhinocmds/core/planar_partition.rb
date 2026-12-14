# frozen_string_literal: true

require_relative 'geometry'

module BenRhinoCmds
  module Core
    # XY arrangement of a polygon (with holes) and finite cutting segments.
    class PlanarPartition
      TOLERANCE = 1e-6 # inches, for clipping and coalescing computed intersections

      Region = Struct.new(:rings, :loops, :area) do
        def location(point)
          outer, *holes = loops
          location = PlanarPartition.location(point, outer)
          return location unless location == :inside

          holes.each do |hole|
            case PlanarPartition.location(point, hole)
            when :boundary then return :boundary
            when :inside then return :outside
            end
          end
          :inside
        end
      end

      attr_reader :regions

      def self.location(point, ring)
        inside = false
        ring.each_with_index do |b, index|
          a = ring[index - 1]
          chord = b - a
          offset = point - a
          length = chord.norm
          if length > TOLERANCE && offset.cross(chord).norm <= TOLERANCE * length &&
             offset.dot(chord).between?(-TOLERANCE * length, length * (length + TOLERANCE))
            return :boundary
          end
          next if (a.y > point.y) == (b.y > point.y)

          inside = !inside if point.x < a.x + (point.y - a.y) * chord.x / chord.y
        end
        inside ? :inside : :outside
      end

      def initialize(loops, cuts)
        @points = []
        @bins = Hash.new { |bins, key| bins[key] = [] }
        @boundary = {}
        @forbidden = {}
        original = Region.new(nil, loops, nil)
        outlines = loops.each_with_index.flat_map do |ring, index|
          ccw = Geometry.loop_normal(ring).z.positive?
          ring = ring.reverse if ccw != index.zero?
          ring.each_with_index.map { |point, i| [ring[i - 1], point] }
        end
        segments = outlines + cuts.reject { |a, b| a.near?(b, TOLERANCE) }
        edges = node(segments, outlines.size, original)
        @regions = polygonize(edges)
      end

      # Keep the original boundary and the cuts bordering the deleted region.
      # Polygonizing this smaller graph merges the remaining regions.
      def remaining(removed, pick)
        edges = @boundary.dup
        removed.rings.each do |ring|
          ring.each_with_index { |v, i| edges[edge_key(ring[i - 1], v)] = true }
        end
        polygonize(edges.keys).reject { |region| region.location(pick) == :inside }
      end

      private

      def node(segments, boundary_count, original)
        directions = segments.map { |a, b| b - a }
        lengths = directions.map(&:norm)
        parameters = segments.map { [0.0, 1.0] }
        segments.each_index do |i|
          ((i + 1)...segments.size).each do |j|
            offset = segments[j].first - segments[i].first
            u, v = directions.values_at(i, j)
            first, second = lengths.values_at(i, j)
            cross = u.cross(v).z
            if cross.abs > EPSILON * first * second
              t = offset.cross(v).z / cross
              s = offset.cross(u).z / cross
              next unless on_segment?(t, first) && on_segment?(s, second)

              parameters[i] << t.clamp(0.0, 1.0)
              parameters[j] << s.clamp(0.0, 1.0)
            elsif offset.cross(u).norm <= TOLERANCE * first
              add_projections(parameters[i], u, first, offset, offset + v)
              add_projections(parameters[j], v, second, offset * -1, u - offset)
            end
          end
        end

        edges = {}
        segments.each_with_index do |(a, _b), i|
          indices = parameters[i].sort.map { |t| point_index(a + directions[i] * t) }
          indices.each_cons(2) do |u, v|
            next if u == v

            key = edge_key(u, v)
            if i < boundary_count
              @boundary[key] = true
              @forbidden[[v, u]] = true
            else
              midpoint = (@points[u] + @points[v]) * 0.5
              next unless original.location(midpoint) == :inside
            end
            edges[key] = true
          end
        end
        edges.keys
      end

      def add_projections(parameters, direction, length, *offsets)
        offsets.each do |offset|
          t = offset.dot(direction) / (length * length)
          parameters << t.clamp(0.0, 1.0) if on_segment?(t, length)
        end
      end

      def on_segment?(t, length)
        (t * length).between?(-TOLERANCE, length + TOLERANCE)
      end

      def point_index(point)
        x = (point.x / TOLERANCE).floor
        y = (point.y / TOLERANCE).floor
        (x - 1..x + 1).each do |i|
          (y - 1..y + 1).each do |j|
            index = @bins.fetch([i, j], []).find { |id| @points[id].near?(point, TOLERANCE) }
            return index if index
          end
        end
        @bins[[x, y]] << @points.size
        @points << point
        @points.size - 1
      end

      def edge_key(u, v)
        u < v ? [u, v] : [v, u]
      end

      def polygonize(edges)
        positive = []
        negative = []
        walks(edges).each do |walk|
          next if walk.each_with_index.any? { |v, i| @forbidden[[walk[i - 1], v]] }

          simple_rings(walk).each do |ring|
            loop = @points.values_at(*ring)
            area = Geometry.loop_normal(loop).z * 0.5
            region = Region.new([ring], [loop], area)
            if area > TOLERANCE**2
              positive << region
            elsif area < -TOLERANCE**2
              negative << region
            end
          end
        end
        # The clockwise side of an exterior component belongs to the
        # smallest surrounding counterclockwise ring, if there is one.
        by_outer_area = positive.sort_by(&:area)
        negative.each do |hole|
          a, b = hole.loops.first
          midpoint = (a + b) * 0.5
          container = by_outer_area.find { |region| self.class.location(midpoint, region.loops.first) == :inside }
          next unless container

          container.rings.concat(hole.rings)
          container.loops.concat(hole.loops)
          container.area += hole.area
        end
        positive
      end

      def walks(edges)
        neighbors = Hash.new { |hash, key| hash[key] = [] }
        edges.each do |u, v|
          neighbors[u] << v
          neighbors[v] << u
        end
        next_edge = {}
        neighbors.each do |u, adjacent|
          adjacent.sort_by! do |v|
            delta = @points[v] - @points[u]
            Math.atan2(delta.y, delta.x)
          end
          adjacent.each_with_index { |v, i| next_edge[[v, u]] = [u, adjacent[i - 1]] }
        end
        next_edge.keys.each_with_object([]) do |start, walks|
          next unless next_edge.key?(start)

          step = start
          walk = []
          loop do
            walk << step.first
            step = next_edge.delete(step)
            break if step == start
          end
          walks << walk
        end
      end

      def simple_rings(walk)
        # Bridges occur in both directions in one walk. The two-vertex
        # rings they create enclose no area. Articulation points may also
        # separate two genuine rings within one walk.
        rings = []
        path = []
        indices = {}
        (walk + [walk.first]).each do |vertex|
          index = indices[vertex]
          if index
            tail = path.slice!(index + 1, path.size)
            tail.each { |v| indices.delete(v) }
            rings << [vertex] + tail if tail.size >= 2
          else
            indices[vertex] = path.size
            path << vertex
          end
        end
        rings
      end
    end
  end
end

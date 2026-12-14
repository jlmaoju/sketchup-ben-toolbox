# frozen_string_literal: true

module BenRhinoCmds
  module Core
    EPSILON = 1e-8

    class Vec3
      attr_reader :x, :y, :z

      def initialize(x, y, z = 0)
        @x, @y, @z = x.to_f, y.to_f, z.to_f
      end

      def to_a
        [x, y, z]
      end

      def +(other)
        Vec3.new(x + other.x, y + other.y, z + other.z)
      end

      def -(other)
        Vec3.new(x - other.x, y - other.y, z - other.z)
      end

      def *(scale)
        Vec3.new(x * scale, y * scale, z * scale)
      end

      def dot(other)
        x * other.x + y * other.y + z * other.z
      end

      def cross(other)
        Vec3.new(y * other.z - z * other.y, z * other.x - x * other.z, x * other.y - y * other.x)
      end

      def norm
        Math.sqrt(dot(self))
      end

      def unit
        magnitude = norm
        raise ArgumentError, '零长度向量没有方向' if magnitude <= EPSILON

        self * (1.0 / magnitude)
      end

      def near?(other, tolerance = EPSILON)
        (self - other).norm <= tolerance
      end
    end

    module Geometry
      module_function

      def bounds(points)
        min = [Float::INFINITY] * 3
        max = [-Float::INFINITY] * 3
        found = false
        points.each do |point|
          found = true
          point.to_a.each_with_index do |value, axis|
            min[axis] = value if value < min[axis]
            max[axis] = value if value > max[axis]
          end
        end
        found ? [min, max] : nil
      end

      def set_coordinates(point, axes, target)
        values = point.to_a
        axes.each_with_index { |axis, index| values[axis] = target[index] }
        Vec3.new(*values)
      end

      # B must lie between A and C. A reversal is not a removable vertex.
      def straight_through?(a, b, c, tolerance = EPSILON)
        ab = b - a
        bc = c - b
        return false unless ab.dot(bc) > 0

        ab.cross(bc).norm <= tolerance * (c - a).norm
      end

      # Project the second segment onto the first's unit axis. Return its
      # unclipped interval only when the two segments overlap in length.
      def collinear_overlap(origin, axis, length, a, b, tolerance: EPSILON)
        offsets = [a - origin, b - origin]
        return unless offsets.all? { |offset| offset.cross(axis).norm <= tolerance }

        low, high = offsets.map { |offset| offset.dot(axis) }.minmax
        [low, high] if [length, high].min - [0, low].max > tolerance
      end

      def first_segment_overlap(segments, tolerance: EPSILON)
        return if segments.size < 2

        boxes = segments.map { |segment| bounds(segment) }
        # Sweep along the axis that best separates the bounding boxes.
        sweep = (0...3).max_by do |axis|
          extent = boxes.map { |low, high| (low[axis] + high[axis]) * 0.5 }.minmax
          width = boxes.sum { |low, high| high[axis] - low[axis] }
          (extent.last - extent.first) / (width + tolerance)
        end
        order = segments.each_index.sort_by { |i| boxes[i].first[sweep] }
        order.each_with_index do |i, position|
          a, b = segments[i]
          length = (b - a).norm
          next if length <= tolerance

          direction = (b - a) * (1.0 / length)
          low, high = boxes[i]
          ((position + 1)...order.size).each do |j|
            other = order[j]
            other_low, other_high = boxes[other]
            break if other_low[sweep] > high[sweep] + tolerance
            next if (0...3).any? { |axis| other_high[axis] < low[axis] - tolerance || other_low[axis] > high[axis] + tolerance }

            return [i, other] if collinear_overlap(a, direction, length, *segments[other], tolerance: tolerance)
          end
        end
        nil
      end

      def simplified_loop(points)
        distinct = []
        points.each { |point| distinct << point unless distinct.last&.near?(point) }
        distinct.pop if distinct.size > 1 && distinct.first.near?(distinct.last)
        return distinct if distinct.size < 3

        distinct.each_index.each_with_object([]) do |index, result|
          point = distinct[index]
          result << point unless straight_through?(distinct[index - 1], point, distinct[(index + 1) % distinct.size])
        end
      end

      def same_loop?(first, second)
        return false unless first.size == second.size && first.size >= 3

        second.each_index.any? do |start|
          next false unless first.first.near?(second[start])

          [1, -1].any? do |direction|
            first.each_index.all? { |i| first[i].near?(second[(start + i * direction) % second.size]) }
          end
        end
      end

      def loop_normal(points)
        return Vec3.new(0, 0, 0) if points.empty?

        origin = points.first
        points.each_cons(2).reduce(Vec3.new(0, 0, 0)) do |normal, (left, right)|
          normal + (left - origin).cross(right - origin)
        end
      end

      def line_line(p, direction, q, other_direction)
        u = direction.unit
        v = other_direction.unit
        normal = u.cross(v)
        offset = q - p
        return nil if normal.norm <= EPSILON || offset.dot(normal.unit).abs > EPSILON

        p + u * (offset.cross(v).dot(normal) / normal.dot(normal))
      end

      def line_plane(point, direction, plane_point, normal)
        u = direction.unit
        n = normal.unit
        rate = n.dot(u)
        return nil if rate.abs <= EPSILON

        point + u * (n.dot(plane_point - point) / rate)
      end
    end
  end
end

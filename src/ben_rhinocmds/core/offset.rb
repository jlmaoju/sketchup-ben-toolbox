# frozen_string_literal: true

require_relative 'curve_geometry'

module BenRhinoCmds
  module Core
    module Polyline
      module_function

      def offset_xy(points, distance, corner: :miter, arc_segments: 6, closed: false)
        raise ArgumentError, '至少需要两个点' if points.size < 2
        raise ArgumentError, '未知转角类型' unless [:miter, :round, :bevel].include?(corner)
        raise ArgumentError, '分段数须为正整数' unless arc_segments.is_a?(Integer) && arc_segments > 0
        raise ArgumentError, '偏移距离须为有限值' unless distance.finite?

        vertices = points.dup
        vertices.pop if closed && vertices.first.near?(vertices.last)
        raise ArgumentError, '闭合曲线至少需要三个顶点' if closed && vertices.size < 3

        path = closed ? vertices + [vertices.first] : vertices
        directions = path.each_cons(2).map do |a, b|
          delta = Vec3.new(b.x - a.x, b.y - a.y)
          raise ArgumentError, '所选平面的投影含零长度边' if delta.norm <= EPSILON

          delta.unit
        end
        offsets = directions.map { |d| Vec3.new(-d.y, d.x) * distance }
        indices = closed ? (0...vertices.size) : (1...vertices.size - 1)
        result = indices.flat_map do |index|
          offset_corner(vertices[index], directions[index - 1], directions[index], offsets[index - 1],
                        offsets[index], distance, corner, arc_segments)
        end
        result = closed ? result + [result.first] : [path.first + offsets.first] + result + [path.last + offsets.last]
        result = clip_crossings_xy(result, closed: closed)
        if closed
          original_area = signed_area_xy(path)
          new_area = signed_area_xy(result)
          if original_area * new_area <= EPSILON || (original_area * distance > 0 && inward_collapsed?(path, result, distance))
            raise ArgumentError, '偏移后闭合轮廓已坍缩，请减小距离'
          end
        end
        result
      end

      def offset_corner(point, before, after, left, right, distance, corner, segments)
        turn = Math.atan2(before.cross(after).z, before.dot(after))
        raise ArgumentError, '折线包含折返' if Math::PI - turn.abs <= EPSILON
        return [point + left] if turn.abs <= EPSILON

        if turn * distance < 0
          return [point + left, point + right] if corner == :bevel

          if corner == :round
            count = [(turn.abs * segments / (Math::PI / 2) - EPSILON).ceil, 1].max
            return CurveGeometry.arc_points(point, point + left, Vec3.new(0, 0, 1), turn, count)
          end
        end
        [Geometry.line_line(point + left, before, point + right, after)]
      end

      def capped_offset_xy(points, distance, cap:, **options)
        left = offset_xy(points, distance, **options)
        right = offset_xy(points, -distance, **options).reverse
        if cap == :round
          raise ArgumentError, '圆封口的端点因自交裁剪而改变' unless
            ((left.last - points.last).norm - distance.abs).abs <= EPSILON &&
            ((right.last - points.first).norm - distance.abs).abs <= EPSILON

          angle = distance.positive? ? -Math::PI : Math::PI
          z = Vec3.new(0, 0, 1)
          last_cap = CurveGeometry.arc_points(points.last, left.last, z, angle, 12)
          first_cap = CurveGeometry.arc_points(points.first, right.last, z, angle, 12)
          path = left + last_cap[1...-1] + right + first_cap[1...-1]
        else
          path = left + right
        end
        clip_crossings_xy(path + [path.first], closed: true)
      end

      # Clip proper intersections only. The open path keeps its two endpoints.
      # For a loop, retain the largest piece in the source winding.
      def clip_crossings_xy(path, closed:)
        winding = signed_area_xy(path) <=> 0
        clipped = path
        while (hit = first_crossing(clipped, closed))
          i, j, point = hit
          outside = clipped.take(i + 1) + [point] + clipped.drop(j + 1)
          if closed
            inside = [point] + clipped[i + 1..j] + [point]
            clipped = [outside, inside].max_by do |part|
              area = signed_area_xy(part)
              [area * winding > 0 ? 1 : 0, area.abs]
            end
          else
            clipped = outside
          end
        end
        if closed && (clipped.size < 4 || signed_area_xy(clipped).abs <= EPSILON)
          raise ArgumentError, '偏移后未得到有效的闭合轮廓'
        end

        clipped
      end

      def first_crossing(path, closed)
        last = path.size - 2
        (0..last).each do |i|
          (i + 2..last).each do |j|
            next if closed && i.zero? && j == last

            point = crossing_xy(path[i], path[i + 1], path[j], path[j + 1])
            return [i, j, point] if point
          end
        end
        nil
      end

      def crossing_xy(a, b, c, d)
        u = b - a
        v = d - c
        denom = u.cross(v).z
        return if denom.abs <= EPSILON

        t = (c - a).cross(v).z / denom
        s = (c - a).cross(u).z / denom
        return unless t > EPSILON && t < 1 - EPSILON && s > EPSILON && s < 1 - EPSILON

        first = a + u * t
        second = c + v * s
        first.near?(second) ? first : nil
      end

      def signed_area_xy(path)
        return 0.0 if path.empty?

        origin = path.first
        path.each_cons(2).sum { |a, b| (a - origin).cross(b - origin).z } * 0.5
      end

      def inward_collapsed?(source, result, distance)
        edges = source.each_cons(2).to_a
        result.any? do |point|
          flat = Vec3.new(point.x, point.y)
          edges.any? do |a, b|
            nearest = CurveGeometry.closest_on_segment(flat, Vec3.new(a.x, a.y), Vec3.new(b.x, b.y))
            (flat - nearest).norm < distance.abs - EPSILON
          end
        end
      end
    end
  end
end

# frozen_string_literal: true

require_relative 'geometry'

module BenRhinoCmds
  module Core
    module CurveGeometry
      Frame = Struct.new(:origin, :xaxis, :yaxis, :normal) do
        def project(point)
          delta = point - origin
          Vec3.new(delta.dot(xaxis), delta.dot(yaxis), delta.dot(normal))
        end

        def lift(point)
          origin + xaxis * point.x + yaxis * point.y + normal * point.z
        end
      end

      Fillet = Struct.new(:corner, :ends, :tangencies, :center, :normal, :angle, :samples)

      module_function

      def plane(points, preferred_normal)
        origin = points.first
        first = points.find { |point| !point.near?(origin) }
        raise ArgumentError, '曲线没有可用的边' unless first

        xaxis = (first - origin).unit
        cross = points.map { |point| xaxis.cross(point - origin) }.max_by(&:norm)
        normal = if cross.norm > EPSILON
                   cross.unit
                 else
                   side = preferred_normal.cross(xaxis)
                   side = Vec3.new(1, 0, 0).cross(xaxis) if side.norm <= EPSILON
                   side = Vec3.new(0, 1, 0).cross(xaxis) if side.norm <= EPSILON
                   xaxis.cross(side).unit
                 end
        normal = normal * -1 if normal.dot(preferred_normal).negative?
        Frame.new(origin, xaxis, normal.cross(xaxis).unit, normal)
      end

      def parameter(point, a, b)
        direction = b - a
        (point - a).dot(direction) / direction.dot(direction)
      end

      def closest_on_segment(point, a, b)
        a + (b - a) * parameter(point, a, b).clamp(0.0, 1.0)
      end

      def on_segment?(point, a, b)
        closest_on_segment(point, a, b).near?(point)
      end

      def arc_points(center, first, normal, angle, segments)
        radial = first - center
        tangent = normal.unit.cross(radial)
        (0..segments).map do |index|
          phase = angle * index / segments
          center + radial * Math.cos(phase) + tangent * Math.sin(phase)
        end
      end

      # Tangent points on two rays starting at their common corner.
      def fillet_tangencies(corner, along_first, along_second, radius)
        raise ArgumentError, '半径须大于等于零' unless radius.finite? && radius >= 0
        return [corner, corner, nil] if radius.zero?

        a = along_first.unit
        b = along_second.unit
        angle = Math.atan2(a.cross(b).norm, a.dot(b))
        raise ArgumentError, '共线射线无法求圆角' if angle <= EPSILON || Math::PI - angle <= EPSILON

        reach = radius / Math.tan(angle / 2)
        center = corner + (a + b).unit * (radius / Math.sin(angle / 2))
        [corner + a * reach, corner + b * reach, center]
      end

      def fillet(first, second, radius, segments_per_quarter: 6)
        raise ArgumentError, '每 90° 的分段数须为正整数' unless segments_per_quarter.is_a?(Integer) && segments_per_quarter.positive?

        tip_a, far_a = first
        tip_b, far_b = second
        corner = Geometry.line_line(tip_a, far_a - tip_a, tip_b, far_b - tip_b)
        raise ArgumentError, '两条边须共面且相交或可延长相交' unless corner

        directions = [[tip_a, far_a], [tip_b, far_b]].map do |tip, far|
          inward = (far - tip).unit
          raise ArgumentError, '交点在远端之外，请确认拾取端点' unless (far - corner).dot(inward) > EPSILON

          inward
        end
        left, right, center = fillet_tangencies(corner, *directions, radius)
        [[far_a, left, directions[0]], [far_b, right, directions[1]]].each do |far, touch, inward|
          raise ArgumentError, '半径过大，切点到达或越过远端' unless (far - touch).dot(inward) > EPSILON
        end
        ends = [far_a, far_b]
        return Fillet.new(corner, ends, [left, right], nil, nil, 0, [left]) unless center

        first_radius = left - center
        second_radius = right - center
        cross = first_radius.cross(second_radius)
        angle = Math.atan2(cross.norm, first_radius.dot(second_radius))
        segments = [(angle * segments_per_quarter / (Math::PI / 2) - EPSILON).ceil, 1].max
        normal = cross.unit
        samples = arc_points(center, left, normal, angle, segments)
        samples[-1] = right
        Fillet.new(corner, ends, [left, right], center, normal, angle, samples)
      end

      def circle(points, frame)
        xy = points.map { |point| frame.project(point) }
        return unless xy.size >= 3 && xy.all? { |point| point.z.abs <= EPSILON }

        a, b, c = xy.take(3)
        ab = b - a
        ac = c - a
        return if ab.cross(ac).norm <= EPSILON

        u = Vec3.new(-ab.y, ab.x)
        v = Vec3.new(-ac.y, ac.x)
        center = Geometry.line_line(a + ab * 0.5, u, a + ac * 0.5, v)
        return unless center

        radius = (a - center).norm
        return unless xy.all? { |point| ((point - center).norm - radius).abs <= [EPSILON, radius * 1e-8].max }

        angles = xy.each_cons(2).map do |left, right|
          first = left - center
          second = right - center
          Math.atan2(first.cross(second).z, first.dot(second))
        end
        return if angles.any? { |angle| angle * angles.first <= 0 }

        [frame.lift(center), radius, angles.sum]
      end
    end
  end
end

# frozen_string_literal: true

require_relative 'curve_geometry'

module BenRhinoCmds
  module Core
    module Polyline
      module_function

      def divide(points, count: nil, step: nil)
        divide_samples(points, count: count, step: step).map(&:first)
      end

      def divide_samples(points, count: nil, step: nil)
        raise ArgumentError, '指定段数或段长' unless count.nil? != step.nil?
        raise ArgumentError, '至少需要两个点' if points.size < 2

        lengths = points.each_cons(2).map { |a, b| (b - a).norm }
        total = lengths.sum
        raise ArgumentError, '折线长度为零' if total <= EPSILON
        raise ArgumentError, '段数须为正整数' if count && (!count.is_a?(Integer) || count < 1)

        spacing = count ? total / count : step.to_f
        raise ArgumentError, '段长须为正数' unless spacing.finite? && spacing > 0

        segment = 0
        covered = 0.0
        result = [[points.first, nil]]
        index = 1
        while (distance = index * spacing) < total - EPSILON
          while covered + lengths[segment] < distance || lengths[segment].zero?
            covered += lengths[segment]
            segment += 1
          end
          fraction = (distance - covered) / lengths[segment]
          result << [points[segment] + (points[segment + 1] - points[segment]) * fraction, segment]
          index += 1
        end
        result << [points.last, nil]
        result
      end

      def fillet_tangencies(corner, along_first, along_second, radius)
        CurveGeometry.fillet_tangencies(corner, along_first, along_second, radius)
      end

    end
  end
end

require_relative 'offset'

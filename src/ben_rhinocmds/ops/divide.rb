# frozen_string_literal: true

require_relative 'curve_input'
require_relative 'face_protection'

module BenRhinoCmds
  module Ops
    module Divide
      module_function

      def run(model, items, count: nil, step: nil, output: :points)
        raise ArgumentError, '未知输出方式' unless [:points, :split].include?(output)

        context = Context.new(model)
        paths = CurveInput.paths(context, items)
        samples = paths.map { |path| Core::Polyline.divide_samples(path.points, count: count, step: step) }
        points = paths.zip(samples).flat_map do |path, stations|
          list = path.closed? ? stations[0...-1] : stations
          list.map(&:first)
        end

        Ops.operation(model, 'Divide') do
          created = []
          splits = 0
          if output == :points
            created = points.map { |point| context.entities.add_cpoint(Context.point(point)) }
          else
            edges = paths.flat_map(&:edges)
            guard = FaceProtection.new(context.entities, edges)
            paths.zip(samples).each do |path, stations|
              stations.group_by(&:last).each do |index, list|
                next unless index

                pieces = [path.edges.fetch(index)]
                list.each do |point, _|
                  next if pieces.any? { |edge| edge.vertices.any? { |vertex| Context.vec(vertex.position).near?(point) } }

                  edge = pieces.find do |candidate|
                    a, b = candidate.vertices.map { |vertex| Context.vec(vertex.position) }
                    Core::CurveGeometry.on_segment?(point, a, b)
                  end
                  next unless edge

                  piece = edge.split(Context.point(point))
                  raise '无法在分点处打断边' unless piece && piece.valid?

                  pieces << piece
                  created << piece
                  splits += 1
                end
              end
            end
            report = guard.restore(edges + created, preserve_area: true)
            raise "打断边时有 #{report.lost} 个面未恢复，已撤销" if report.lost.positive? || report.area_changed.positive?
          end
          remainder = step ? paths.map { |path| tail(path.points, step) } : []
          suffix = remainder.empty? ? '' : "，各链末段余量 #{remainder.map { |value| Units.length(value) }.join('、')}"
          summary = "Divide：#{paths.size} 条链，#{points.size} 个分点，#{output == :points ? '已生成参考点' : "打断 #{splits} 处，丢失 0 个面"}#{suffix}"
          Result.new(summary: summary, data: { points: points, entities: created, splits: splits, remainder: remainder })
        end
      end

      def tail(points, step)
        length = points.each_cons(2).sum { |a, b| (b - a).norm }
        remainder = length % step
        (step - remainder <= Core::EPSILON || remainder <= Core::EPSILON) ? 0.0 : remainder
      end
    end
  end
end

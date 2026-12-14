# frozen_string_literal: true

require_relative 'face_protection'
require_relative '../core/chains'
require_relative '../units'

module BenRhinoCmds
  module Ops
    class Join
      EdgeReplacement = Struct.new(:edges, :start, :stop, :style)

      def self.applicable?(item)
        item.is_a?(Sketchup::Edge) || item.is_a?(Sketchup::Curve) || item.is_a?(Sketchup::Face)
      end

      def self.run(model, items, tolerance:, merge_collinear: true)
        unless tolerance.is_a?(Numeric) && tolerance.finite? && tolerance >= 0
          raise ArgumentError, '容差须大于等于零'
        end

        context = Context.new(model)
        edges = Context.edge_roots(context.selection(items), face_edges: true)
        raise ArgumentError, '请选择边、曲线或面' if edges.empty?

        Ops.operation(model, 'Join') { new(context.entities, edges).run(tolerance, merge_collinear) }
      end

      def initialize(entities, edges)
        @entities = entities
        @initial = edges
        @outside_curves = []
      end

      def run(tolerance, merge_collinear)
        face_count = @entities.grep(Sketchup::Face).size
        edges, gaps = close_gaps(@initial, tolerance)
        graph = chains(edges)
        edges, removed, restored = merge_collinear ? merge(edges, graph) : [edges, 0, 0]
        curves, created = weld(chains(edges).chains)
        @outside_curves.dup.each { |remainder| weld(chains(remainder.select(&:valid?)).chains) }
        difference = @entities.grep(Sketchup::Face).size - face_count
        raise "面数量改变（#{format('%+d', difference)}），已撤销" unless difference.zero?

        remaining = nearby_gaps(edges, tolerance)
        branches = graph.branches.size
        summary = "Join：#{@initial.size} 条输入边 → #{edges.size} 条边，生成 #{created} 条曲线（结果共 #{curves.size} 条），" \
                  "闭合 #{gaps} 处间隙，合并减少 #{removed} 条共线边，" \
                  "#{branches} 处分叉，重建 #{restored} 个面，丢失 0 个面（容差 #{Units.length(tolerance)}）"
        summary += "，#{remaining.size} 处间隙超出容差未闭合（最近 #{Units.length(remaining.min)}）" unless remaining.empty?
        Result.new(summary: summary,
                   data: { edges: edges, curves: curves, created: created, gaps: gaps, open_gaps: remaining.size,
                           nearest_open_gap: remaining.min,
                           removed: removed, branches: branches, restored_faces: restored, lost_faces: 0 })
      end

      private

      def chains(edges)
        Core::Chains.build(edges.to_h { |edge| [edge, edge.vertices] })
      end

      def nearby_gaps(edges, tolerance)
        return [] unless tolerance.positive?

        # The ends of one connected shape do not imply a missing connection.
        included = edges.to_h { |edge| [edge, true] }
        components = {}
        points = {}
        edges.each_with_index do |edge, component|
          stack = edge.vertices.reject { |vertex| components.key?(vertex) }
          until stack.empty?
            vertex = stack.pop
            next if components.key?(vertex)

            components[vertex] = component
            incident = vertex.edges
            points[vertex] = Context.vec(vertex.position) if incident.size == 1
            incident.each { |member| stack.concat(member.vertices) if included.key?(member) }
          end
        end
        upper = tolerance * 20
        Core::Chains.gap_pairs(points, upper, minimum: tolerance, exclusive_limit: true) do |a, b|
          components[a] != components[b]
        end.map { |a, b| (points[a] - points[b]).norm }
      end

      def close_gaps(edges, tolerance)
        vertices = edges.flat_map(&:vertices).uniq.select { |vertex| vertex.edges.size == 1 }
        incident = vertices.to_h { |vertex| [vertex, vertex.edges.first] }
        points = vertices.to_h { |vertex| [vertex, Context.vec(vertex.position)] }
        pairs = Core::Chains.gap_pairs(points, tolerance) { |a, b| incident.fetch(a) != incident.fetch(b) }
        return [edges, 0] if pairs.empty?

        # Reinsert the edge at the new endpoint. Moving a vertex alone can leave
        # two coincident but topologically separate vertices.
        targets = pairs.to_h { |keep, move| [move, keep.position] }
        replacements = targets.keys.map { |vertex| incident.fetch(vertex) }.uniq.map do |edge|
          a, b = edge.vertices.map { |vertex| targets.fetch(vertex) { vertex.position } }
          replacement([edge], a, b)
        end
        next_edges, new_edges = replace(edges, replacements)
        replaced = replacements.map { |item| item.edges.first }.zip(new_edges).to_h
        pairs.each do |keep, move|
          a = replaced.fetch(incident.fetch(keep)) { incident.fetch(keep) }
          b = replaced.fetch(incident.fetch(move))
          shared = (a.vertices & b.vertices).any? { |vertex| Context.vec(vertex.position).near?(Context.vec(targets.fetch(move))) }
          raise '闭合后端点未合并为同一个顶点' unless a != b && shared
        end
        [next_edges, pairs.size]
      end

      def merge(edges, graph)
        vertices = graph.chains.flat_map(&:vertices).uniq
        points = vertices.to_h { |vertex| [vertex, Context.vec(vertex.position)] }
        degrees = vertices.to_h { |vertex| [vertex, vertex.edges.size] }
        replacements = graph.chains.flat_map do |chain|
          Core::Chains.straight_runs(chain, points, degrees).map do |run, start, stop|
            replacement(run, start.position, stop.position)
          end
        end
        return [edges, 0, 0] if replacements.empty?

        old_edges = replacements.flat_map(&:edges)
        guard = FaceProtection.new(@entities, old_edges)
        new_selection, new_edges = replace(edges, replacements)
        report = guard.restore(new_edges, preserve_area: true)
        if report.lost.positive? || report.area_changed.positive?
          raise "面保护未通过，#{report.lost} 个面未恢复，#{report.area_changed} 个面面积改变，已撤销"
        end

        [new_selection, old_edges.size - new_edges.size, report.restored]
      end

      def replacement(edges, start, stop)
        first = edges.first
        style = { layer: first.layer, material: first.material, soft: first.soft?,
                  smooth: first.smooth?, hidden: first.hidden? }
        EdgeReplacement.new(edges, start, stop, style)
      end

      def replace(selection, replacements)
        old_edges = replacements.flat_map(&:edges)
        old_edges.map(&:curve).compact.uniq.each { |curve| explode(curve) }
        unchanged = selection - old_edges
        @entities.erase_entities(old_edges)
        other_edges = @entities.grep(Sketchup::Edge).to_h { |edge| [edge, true] }
        new_edges = replacements.map do |item|
          edge = @entities.add_line(item.start, item.stop)
          unless edge && spans?(edge, item.start, item.stop) && !other_edges.key?(edge)
            raise '重建边时未能保留预期端点'
          end

          item.style.each { |key, value| edge.public_send("#{key}=", value) }
          edge
        end
        unless new_edges.uniq.size == new_edges.size && other_edges.keys.all?(&:valid?) && new_edges.all?(&:valid?)
          raise '重建边与现有几何冲突'
        end

        [unchanged + new_edges, new_edges]
      end

      def spans?(edge, start, stop)
        endpoints = edge.vertices.map { |vertex| Context.vec(vertex.position) }
        [start, stop].map { |point| Context.vec(point) }.all? do |point|
          endpoints.any? { |endpoint| endpoint.near?(point) }
        end
      end

      def explode(curve)
        edges = curve.edges
        remainder = edges - @initial
        @outside_curves << remainder unless remainder.empty?
        edges.first.explode_curve
      end

      def weld(chain_list)
        keep = {}
        chain_list.each do |chain|
          curve = chain.edges.first.curve
          keep[chain] = curve if curve && curve.edges.size == chain.edges.size && chain.edges.all? { |edge| edge.curve == curve }
        end
        rebuild = chain_list.reject { |chain| keep.key?(chain) }
        rebuild.flat_map { |chain| chain.edges.map(&:curve) }.compact.uniq.each { |curve| explode(curve) }
        created = rebuild.each_with_object([]) do |chain, curves|
          next if chain.edges.size < 2

          welded = @entities.weld(chain.edges)
          if welded.size != 1 || !chain.edges.all? { |edge| edge.curve == welded.first }
            raise '焊接未得到预期的单条曲线'
          end

          curves.concat(welded)
        end
        [keep.values + created, created.size]
      end
    end
  end
end

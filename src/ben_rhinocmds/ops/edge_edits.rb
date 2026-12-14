# frozen_string_literal: true

require_relative 'curve_input'
require_relative 'face_protection'
require_relative 'trim_face'

module BenRhinoCmds
  module Ops
    module EdgeEdits
      Geometry = Core::Geometry
      Curve = Core::CurveGeometry
      CONTAINED = [Sketchup::Face::PointInside, Sketchup::Face::PointOnEdge, Sketchup::Face::PointOnVertex,
                   Sketchup::Face::PointOnFace].freeze

      module_function

      def boundary?(item)
        CurveInput.applicable?(item) || item.is_a?(Sketchup::Face)
      end

      def local_edge!(context, edge)
        unless edge.is_a?(Sketchup::Edge) && context.selection([edge]).any?
          raise ArgumentError, '请拾取当前编辑上下文里的边'
        end
      end

      def points(edge)
        edge.vertices.map { |vertex| Context.vec(vertex.position) }
      end

      def oriented(edge, pick)
        points(edge).sort_by { |point| (point - pick).norm }
      end

      def intersections(start, direction, boundary)
        edge_hits = Context.edge_roots(boundary, face_edges: true).each_with_object([]) do |edge, hits|
          a, b = points(edge)
          hit = Geometry.line_line(start, direction, a, b - a)
          hits << hit if hit && Curve.on_segment?(hit, a, b)
        end
        boundary.grep(Sketchup::Face).each do |face|
          hit = Geometry.line_plane(start, direction, Context.vec(face.vertices.first.position), Context.vec(face.normal))
          edge_hits << hit if hit && CONTAINED.include?(face.classify_point(Context.point(hit)))
        end
        edge_hits
      end

      def add_line(entities, a, b)
        edge = entities.add_line(Context.point(a), Context.point(b))
        unless edge && edge.valid? && [a, b].all? { |point| points(edge).any? { |end_point| point.near?(end_point) } }
          raise '未能创建所需线段，请检查尺寸与现有几何'
        end
        edge
      end

      def style(edge)
        { layer: edge.layer, material: edge.material, soft: edge.soft?, smooth: edge.smooth?, hidden: edge.hidden? }
      end

      def apply_style(edge, style)
        style.each { |key, value| edge.public_send("#{key}=", value) }
        edge
      end

      def explode_curves(edges)
        edges.map(&:curve).compact.uniq.map do |curve|
          members = curve.edges
          members.first.explode_curve
          members
        end
      end

      def weld_remainders(entities, curves, removed)
        curves.each do |members|
          remainder = (members - removed).select(&:valid?)
          CurveInput.weld(entities, remainder) unless remainder.empty?
        end
      end
    end

    module Fillet
      module_function

      def plan(context, first, first_pick, second, second_pick, radius:, segments: 6)
        [first, second].each { |edge| EdgeEdits.local_edge!(context, edge) }
        raise ArgumentError, '请选择两条不同的边' if first == second

        EdgeEdits::Curve.fillet(EdgeEdits.oriented(first, first_pick), EdgeEdits.oriented(second, second_pick),
                                radius, segments_per_quarter: segments)
      end

      def run(model, first, first_pick, second, second_pick, radius:, segments: 6)
        context = Context.new(model)
        preview = plan(context, first, first_pick, second, second_pick, radius: radius, segments: segments)
        old_edges = [first, second]
        Ops.operation(model, 'Fillet') do
          styles = old_edges.map { |edge| EdgeEdits.style(edge) }
          shared = (first.vertices & second.vertices).first
          edit_loop = loop_edit(shared, preview)
          guard = FaceProtection.new(context.entities, old_edges, loop_edit: edit_loop)
          original_curves = EdgeEdits.explode_curves(old_edges)
          context.entities.erase_entities(old_edges)
          arc = if preview.center
                  radial = preview.tangencies.first - preview.center
                  CurveInput.arc(context.entities, preview.center, radial, preview.normal, preview.angle, preview.samples.size - 1)
                else
                  []
                end
          straight = preview.ends.zip(preview.tangencies, styles).map do |end_point, touch, style|
            EdgeEdits.apply_style(EdgeEdits.add_line(context.entities, end_point, touch), style)
          end
          if arc.empty?
            raise '两条边未在尖角处共用顶点' if (straight[0].vertices & straight[1].vertices).empty?
          else
            arc_vertices = arc.flat_map(&:vertices)
            raise '圆弧端点未与直边连接' if straight.any? { |edge| (edge.vertices & arc_vertices).empty? }
          end
          EdgeEdits.weld_remainders(context.entities, original_curves, old_edges)
          faces = guard.restore(straight + arc)
          label = radius.zero? ? '已连接为尖角' : "生成半径 #{Units.length(radius)} 的圆角"
          summary = "Fillet：#{label}，重建 #{faces.restored} 个面，丢失 #{faces.lost} 个面"
          Result.new(summary: summary, data: { edges: straight + arc, arc: arc, geometry: preview, faces: faces })
        end
      end

      def loop_edit(shared, geometry)
        return unless shared

        corner = Context.vec(shared.position)
        lambda do |vertices|
          vertices.each_index.flat_map do |index|
            point = vertices[index]
            previous = vertices[index - 1]
            next_point = vertices[(index + 1) % vertices.size]
            if point.near?(corner) && previous.near?(geometry.ends.first) && next_point.near?(geometry.ends.last)
              geometry.samples
            elsif point.near?(corner) && previous.near?(geometry.ends.last) && next_point.near?(geometry.ends.first)
              geometry.samples.reverse
            else
              [point]
            end
          end
        end
      end
    end

    module Trim
      Plan = Struct.new(:a, :b, :low, :high, :cuts)

      module_function

      def plan(context, edge, pick, boundaries)
        EdgeEdits.local_edge!(context, edge)
        selected = context.selection(boundaries).reject do |item|
          item == edge || (item.is_a?(Sketchup::Curve) && item.edges.include?(edge))
        end
        a, b = EdgeEdits.points(edge)
        hits = EdgeEdits.intersections(a, b - a, selected)
        hits.select! { |hit| EdgeEdits::Curve.on_segment?(hit, a, b) }
        raise ArgumentError, '所拾取边与切割对象没有交点' if hits.empty?

        fractions = hits.map { |hit| EdgeEdits::Curve.parameter(hit, a, b).clamp(0.0, 1.0) }
        limits = ([0.0, 1.0] + fractions).sort.each_with_object([]) do |value, unique|
          unique << value if unique.empty? || ((b - a).norm * (value - unique.last)).abs > Core::EPSILON
        end
        position = EdgeEdits::Curve.parameter(pick, a, b).clamp(0.0, 1.0)
        low, high = limits.each_cons(2).find { |start, stop| position >= start && position <= stop }
        Plan.new(a, b, low, high, limits[1...-1])
      end

      def run(model, edge, pick, boundaries)
        return TrimFace.run(model, edge, pick, boundaries) if edge.is_a?(Sketchup::Face)

        context = Context.new(model)
        cut = plan(context, edge, pick, boundaries)
        Ops.operation(model, 'Trim') do
          guard = FaceProtection.new(context.entities, [edge])
          curves = EdgeEdits.explode_curves([edge])
          pieces = [edge]
          cut.cuts.each do |fraction|
            point = cut.a + (cut.b - cut.a) * fraction
            target = pieces.find { |piece| EdgeEdits::Curve.on_segment?(point, *EdgeEdits.points(piece)) }
            part = target&.split(Context.point(point))
            raise '未能在切割交点处打断边' unless part && part.valid?

            pieces << part
          end
          removed = pieces.find do |piece|
            a, b = EdgeEdits.points(piece)
            t = EdgeEdits::Curve.parameter((a + b) * 0.5, cut.a, cut.b)
            t > cut.low && t < cut.high
          end
          raise '未找到需要删除的线段' unless removed

          kept = pieces - [removed]
          context.entities.erase_entities([removed])
          EdgeEdits.weld_remainders(context.entities, curves.map { |members| (members - [edge]) + kept }, [removed])
          kept.select!(&:valid?)
          faces = guard.restore(kept)
          length = (cut.b - cut.a).norm * (cut.high - cut.low)
          summary = "Trim：删除 #{Units.length(length)} 的线段，重建 #{faces.restored} 个面，丢失 #{faces.lost} 个面"
          Result.new(summary: summary, data: { edges: kept, length: length, faces: faces })
        end
      end
    end
  end
end

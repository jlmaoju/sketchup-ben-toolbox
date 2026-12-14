# frozen_string_literal: true

require_relative 'context'
require_relative '../core/chains'
require_relative '../core/polyline'
require_relative '../units'

module BenRhinoCmds
  module Ops
    module CurveInput
      Path = Struct.new(:edges, :vertices, :points) do
        def closed?
          # add_edges can leave two distinct vertices at the seam of a loop.
          vertices.first == vertices.last || (edges.size >= 3 && points.first.near?(points.last))
        end

        def arc?
          curve = edges.first.curve
          curve.is_a?(Sketchup::ArcCurve) && curve.edges.size == edges.size && edges.all? { |edge| edge.curve == curve }
        end
      end

      module_function

      def applicable?(item)
        item.is_a?(Sketchup::Edge) || item.is_a?(Sketchup::Curve)
      end

      def paths(context, items)
        edges = Context.edge_roots(context.selection(items), face_edges: false)
        raise ArgumentError, '请选择边或曲线' if edges.empty?

        graph = Core::Chains.build(edges.to_h { |edge| [edge, edge.vertices] })
        raise ArgumentError, '选择含有分叉，请先选定要处理的链' unless graph.branches.empty?

        graph.chains.map do |chain|
          Path.new(chain.edges, chain.vertices, chain.vertices.map { |vertex| Context.vec(vertex.position) })
        end
      end

      def axis(context, name)
        Context.vec(context.frame(:axes).public_send(name)).unit
      end

      def axis_plane(context)
        axes = context.frame(:axes)
        xaxis = Context.vec(axes.xaxis).unit
        zaxis = Context.vec(axes.zaxis).unit
        Core::CurveGeometry::Frame.new(Context.vec(axes.origin), xaxis, zaxis.cross(xaxis).unit, zaxis)
      end

      def local_points(points, transform)
        points.map { |point| Context.point(point).transform(transform) }
      end

      def arc(entities, center, radial, normal, angle, segments)
        edges = entities.add_arc(Context.point(center), Geom::Vector3d.new(*radial.unit.to_a),
                                Geom::Vector3d.new(*normal.to_a), radial.norm, 0.0, angle, segments)
        raise '未能创建圆弧' if edges.empty?

        edges
      end

      def weld(entities, edges)
        return [] if edges.size < 2

        graph = Core::Chains.build(edges.uniq.to_h { |edge| [edge, edge.vertices] })
        graph.chains.each_with_object([]) do |chain, curves|
          next if chain.edges.size < 2

          welded = entities.weld(chain.edges)
          unless welded.size == 1 && chain.edges.all? { |edge| edge.curve == welded.first }
            raise '未能把连续边焊接为一条曲线'
          end

          curves.concat(welded)
        end
      end
    end
  end
end

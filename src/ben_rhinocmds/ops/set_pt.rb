# frozen_string_literal: true

require_relative 'face_protection'

module BenRhinoCmds
  module Ops
    module SetPt
      module_function

      def applicable?(item)
        item.is_a?(Sketchup::Edge) || item.is_a?(Sketchup::Face) ||
          item.is_a?(Sketchup::Curve) || Context.instance?(item)
      end

      # target is ordered by axes, in the chosen reference frame.
      def run(model, items, axes:, target:, frame: :world)
        unless !axes.empty? && axes.uniq == axes && (axes - [0, 1, 2]).empty? &&
               target.size == axes.size && target.all? { |value| value.is_a?(Numeric) && value.finite? }
          raise ArgumentError, '请为每个开启的轴提供一个目标坐标'
        end

        context = Context.new(model)
        selected = context.selection(items).select { |item| applicable?(item) }
        raise ArgumentError, '请选择边、曲线、面或实例' if selected.empty?

        edges = Context.edge_roots(selected, face_edges: true)
        vertices = edges.flat_map(&:vertices).uniq
        instances = selected.select { |item| Context.instance?(item) }
        raise ArgumentError, '选择中含有锁定的实例' if instances.any?(&:locked?)

        frame_to_local = context.frame_to_local(frame)
        local_to_frame = frame_to_local.inverse
        frame_to_world = context.frame(frame)
        destinations = vertices.to_h do |vertex|
          # Active entities are exposed in model space while their instance is open.
          local = vertex.position.transform(context.to_local)
          position = Context.vec(local.transform(local_to_frame))
          point = Core::Geometry.set_coordinates(position, axes, target)
          [vertex, Context.point(point).transform(frame_to_local).transform(context.to_world)]
        end

        instance_moves = instances.to_h do |instance|
          # Compute the instance bounds in the requested frame, including rotations and scale.
          bounds = Core::Geometry.bounds(Context.points([instance], frame_to_world.inverse))
          raise ArgumentError, '选择中有空实例，无法确定对齐基点' unless bounds

          min, max = bounds
          base = Core::Vec3.new((min[0] + max[0]) / 2, (min[1] + max[1]) / 2, min[2])
          point = Core::Geometry.set_coordinates(base, axes, target)
          vector = Context.point(base).transform(frame_to_world).vector_to(Context.point(point).transform(frame_to_world))
          [instance, Geom::Transformation.translation(vector) * instance.transformation]
        end

        Ops.operation(model, 'SetPt') do
          affected_edges = vertices.flat_map(&:edges).uniq
          guard = FaceProtection.new(context.entities, affected_edges, destinations)
          moving = vertices.reject { |vertex| Context.vec(vertex.position).near?(Context.vec(destinations.fetch(vertex))) }
          collapsed = affected_edges.select do |edge|
            a, b = edge.vertices.map { |vertex| destinations.fetch(vertex) { vertex.position } }
            Context.vec(a).near?(Context.vec(b))
          end
          unless moving.empty?
            vectors = moving.map { |vertex| vertex.position.vector_to(destinations.fetch(vertex)) }
            context.entities.transform_by_vectors(moving, vectors)
            unless moving.all? { |vertex| !vertex.valid? || Context.vec(vertex.position).near?(Context.vec(destinations.fetch(vertex))) }
              raise '顶点变换未到达目标位置'
            end
          end
          collapsed.select!(&:valid?)
          context.entities.erase_entities(collapsed) unless collapsed.empty?
          instance_moves.each { |instance, placement| instance.transformation = placement }
          faces = guard.restore(affected_edges)
          summary = "SetPt：设置 #{vertices.size} 个顶点、对齐 #{instances.size} 个实例，重建 #{faces.restored} 个面，丢失 #{faces.lost} 个面"
          Result.new(summary: summary, data: { vertices: vertices.size, instances: instances.size, faces: faces })
        end
      end
    end
  end
end

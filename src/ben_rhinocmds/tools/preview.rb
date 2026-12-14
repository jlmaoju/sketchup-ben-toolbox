# frozen_string_literal: true

require_relative 'base'
require_relative '../ops/curve_input'

module BenRhinoCmds
  module Tools
    class Preview < Base
      CoreMath = Core::CurveGeometry

      def activate
        @input_point = Sketchup::InputPoint.new
        @strips = []
        super
      end

      def onMouseMove(_flags, x, y, view)
        return unless available?

        @hover = [x, y, view]
        update_preview
      end

      def draw(view)
        return if @strips.empty?

        view.drawing_color = Sketchup::Color.new(17, 157, 168)
        view.line_width = 3
        @strips.each do |strip|
          points = strip.map { |point| Ops::Context.point(point) }
          view.draw(GL_LINE_STRIP, points) if points.size >= 2
        end
      end

      def getExtents
        bounds = Geom::BoundingBox.new
        bounds.add(model.bounds) if model.bounds.valid?
        @strips.flatten.each { |point| bounds.add(Ops::Context.point(point)) }
        bounds
      end

      protected

      def context
        Ops::Context.new(model)
      end

      def publish
        super
        update_preview if @hover
      end

      def update_preview
        x, y, view = @hover
        @strips = @selecting ? [] : preview_at(x, y, view)
        view.invalidate
      rescue ArgumentError => error
        @strips = []
        view.tooltip = error.message
        view.invalidate
      end

      def preview_at(_x, _y, _view)
        []
      end

      def input_position(x, y, view)
        @input_point.pick(view, x, y)
        return unless @input_point.valid?

        local = @input_point.position.transform(context.to_local)
        Ops::Context.vec(local.transform(context.to_world))
      end

      def pick_ray(x, y, view)
        origin, direction = view.pickray(x, y)
        edit = context
        [Ops::Context.vec(origin.transform(edit.to_local)), Ops::Context.vec(direction.transform(edit.to_local)), edit]
      end

      def edge_pick(x, y, view)
        picker = view.pick_helper
        picker.do_pick(x, y)
        edge = picker.picked_edge
        return unless edge.is_a?(Sketchup::Edge) && context.selection([edge]).any?

        origin, ray, edit = pick_ray(x, y, view)
        a, b = edge.vertices.map { |vertex| Ops::Context.vec(vertex.position.transform(edit.to_local)) }
        direction = b - a
        ratio = axis_parameter(a, direction, origin, ray, edit.to_world)
        point = Ops::Context.point(a + direction * (ratio || 0.5).clamp(0.0, 1.0))
        [edge, Ops::Context.vec(point.transform(edit.to_world))]
      end

      # Solve in the world metric so nonuniform edit scaling does not bias the pick.
      def axis_parameter(base, axis, origin, ray, to_world)
        axis, ray, offset = [axis, ray, origin - base].map do |vector|
          Ops::Context.vec(Geom::Vector3d.new(*vector.to_a).transform(to_world))
        end
        ray = ray.unit
        normal = axis.cross(ray)
        return if normal.norm <= Core::EPSILON

        offset.cross(ray).dot(normal) / normal.dot(normal)
      end
    end
  end
end

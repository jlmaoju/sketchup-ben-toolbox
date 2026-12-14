# frozen_string_literal: true

require_relative 'preview'
require_relative '../ops/extrude'

module BenRhinoCmds
  module Tools
    class Extrude < Preview
      def initialize(model, name, op, surfaces:)
        @op = op
        @surfaces = surfaces
        @direction_points = []
        directions = surfaces ? { normal: '各自法线', axes: '当前坐标轴Z', pick: '拾取' } :
                               { axes: '当前坐标轴Z', pick: '拾取' }
        fields = [
          Options::Field.new(:distance, '距离', 0.0, nil, :signed),
          Options::Field.new(:direction, '方向', directions.keys.first, directions),
          Options::Field.new(:two_sides, '两侧', false, Options::YES_NO),
          Options::Field.new(:cap, '封口', surfaces, Options::YES_NO),
          Options::Field.new(:grouped, '输出成组', true, Options::YES_NO)
        ]
        fields << Options::Field.new(:delete, '删除输入', false, Options::YES_NO) if surfaces
        super(model, name, fields)
      end

      def activate
        @nested_picks = {}
        super
      end

      def enableVCB?
        !@selecting
      end

      def selected
        super + nested_selection
      end

      def draw(view)
        super
        picks = nested_selection
        return if picks.empty?

        view.drawing_color = Sketchup::Color.new(50, 113, 240)
        view.line_width = 3
        picks.each do |pick|
          pick.face.loops.each do |loop|
            points = loop.vertices.map { |vertex| vertex.position.transform(pick.transformation) }
            view.draw(GL_LINE_LOOP, points)
          end
        end
      end

      protected

      def nested_selection
        return [] unless @nested_picks && !@nested_picks.empty?

        edit = context
        @nested_picks.values.select { |pick| pick.valid_in?(edit) }
      end

      def pick_selection(picker, view)
        root = picker.best_picked
        if @surfaces && Ops::Context.instance?(root) && (face = picker.picked_face)
          path = picker.count.times.lazy.map { |index| picker.path_at(index) }.find do |candidate|
            candidate&.first == root && candidate.last == face
          end
          if path
            if @nested_picks.key?(path)
              @nested_picks.delete(path)
            else
              @nested_picks[path] = Ops::ExtrudeSrf::FacePick.from_path(path)
            end
            publish
            view.invalidate
            return
          end
        end
        super
      end

      def applicable?(item)
        @surfaces ? item.is_a?(Sketchup::Face) : Ops::CurveInput.applicable?(item)
      end

      def selection_hint
        @surfaces ? '请选择一个或多个面' : '请选择曲线或边链'
      end

      def hint
        if picking_direction?
          @direction_points.empty? ? '拾取方向起点' : '拾取方向终点'
        else
          '输入拉伸距离，或移动鼠标预览后点击确认'
        end
      end

      def vcb_label
        '拉伸距离'
      end

      def picking_direction?
        @options[:direction] == :pick && @direction_points.size < 2
      end

      def direction
        return @options[:direction] unless @options[:direction] == :pick
        raise ArgumentError, '请先拾取两个方向点' if picking_direction?

        @direction_points.last - @direction_points.first
      end

      def process(text)
        @options.write_number(:distance, text) unless text.empty?
        if picking_direction?
          publish
        else
          execute(@options[:distance])
        end
      end

      def picked_target(x, y, view)
        if picking_direction?
          point = input_position(x, y, view)
          return unless point
          raise ArgumentError, '方向起点与终点重合' if @direction_points.any? { |origin| origin.near?(point) }

          @direction_points << point
          publish
        else
          profiles = @op.profiles(context, checked_selection, direction: direction)
          execute(drag_distance(x, y, view, profiles) || @options[:distance])
        end
      rescue StandardError => error
        report_error(error)
      end

      def preview_at(x, y, view)
        if picking_direction?
          first = @direction_points.first
          point = input_position(x, y, view)
          return first && point ? [[first, point]] : []
        end

        profiles = @op.profiles(context, selected, direction: direction)
        distance = drag_distance(x, y, view, profiles) || @options[:distance]
        return [] if distance.abs <= Core::EPSILON

        Sketchup.vcb_value = Units.length(distance)
        Ops::Extrusion.preview(profiles, distance, @options[:two_sides])
      end

      def drag_distance(x, y, view, profiles)
        profile = profiles.first
        first = profile.loops.first
        base = first.reduce(Core::Vec3.new(0, 0, 0), :+) * (1.0 / first.size)
        origin, ray, edit = pick_ray(x, y, view)
        local = Ops::Context.vec(Ops::Context.point(base).transform(edit.to_local))
        axis = Ops::Context.vec(Geom::Vector3d.new(*profile.direction.to_a).transform(edit.to_local))
        axis_parameter(local, axis, origin, ray, edit.to_world)
      end

      def execute(distance)
        settings = { distance: distance, direction: direction, two_sides: @options[:two_sides],
                     cap: @options[:cap], grouped: @options[:grouped] }
        settings[:delete_input] = @options[:delete] if @surfaces
        result = @op.run(model, checked_selection, **settings)
        # A drag and a typed distance are remembered through the same field.
        @options.write_number(:distance, distance)
        deliver(result)
      end
    end
  end
end

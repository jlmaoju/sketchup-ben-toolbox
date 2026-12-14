# frozen_string_literal: true

require_relative 'preview'
require_relative '../ops/offset'
require_relative '../ops/divide'
require_relative '../ops/project'
require_relative '../ops/edge_edits'

module BenRhinoCmds
  module Tools
    class Offset < Preview
      FIELDS = [
        Options::Field.new(:distance, '距离', 120.0 / 25.4),
        Options::Field.new(:corner, '角', :miter, { miter: '尖角', round: '圆角', bevel: '倒角' }),
        Options::Field.new(:two_sides, '两侧', false, Options::YES_NO),
        Options::Field.new(:cap, '封口', :none, { none: '无', flat: '平', round: '圆' }),
        Options::Field.new(:plane, '平面', :auto, { auto: '自动', axes: '当前坐标轴XY' }),
        Options::Field.new(:generate_face, '生成面', false, Options::YES_NO)
      ].freeze

      def initialize(model)
        super(model, 'Offset', FIELDS)
      end

      def enableVCB?
        !@selecting
      end

      protected

      def applicable?(item)
        Ops::CurveInput.applicable?(item)
      end

      def selection_hint
        '请选择要偏移的边链或曲线'
      end

      def hint
        suffix = @options[:two_sides] ? '或回车确认两侧偏移' : ''
        "距离 #{Units.length(@options[:distance])}，输入可改距离，点击一侧#{suffix}"
      end

      def vcb_label
        '偏移距离'
      end

      def settings(side)
        { distance: @options[:distance], side: side, corner: @options[:corner], two_sides: @options[:two_sides],
          cap: @options[:cap], plane: @options[:plane], generate_face: @options[:generate_face] }
      end

      def process(text)
        if !text.empty?
          @options.write_number(:distance, text)
          publish
        elsif @options[:two_sides]
          execute_offset(checked_selection, :left)
        else
          raise ArgumentError, '请在视口点击偏移的一侧'
        end
      end

      def side_at(x, y, view)
        origin, ray, edit = pick_ray(x, y, view)
        path = Ops::CurveInput.paths(edit, selected).first
        frame = Ops::Offset.work_plane(edit, path, @options[:plane])
        plane_origin = Ops::Context.vec(Ops::Context.point(frame.origin).transform(edit.to_local))
        plane_x = Ops::Context.vec(Geom::Vector3d.new(*frame.xaxis.to_a).transform(edit.to_local))
        plane_y = Ops::Context.vec(Geom::Vector3d.new(*frame.yaxis.to_a).transform(edit.to_local))
        intersection = Core::Geometry.line_plane(origin, ray, plane_origin, plane_x.cross(plane_y))
        return Ops::Context.vec(Ops::Context.point(intersection).transform(edit.to_world)) if intersection

        input_position(x, y, view) || :left
      end

      def preview_at(x, y, view)
        Ops::Offset.plan(context, selected, **settings(side_at(x, y, view))).flat_map do |output|
          [output.points] + output.band_ends
        end
      end

      def picked_target(x, y, view)
        items = checked_selection
        execute_offset(items, side_at(x, y, view))
      rescue StandardError => error
        report_error(error)
      end

      def execute_offset(items, side)
        result = Ops::Offset.run(model, items, **settings(side))
        model.selection.clear
        model.selection.add(result.data[:edges])
        deliver(result)
      end
    end

    class Divide < Base
      FIELDS = [
        Options::Field.new(:mode, '方式', :count, { count: '段数', length: '长度' }),
        Options::Field.new(:count, '段数', 5, nil, :integer),
        Options::Field.new(:length, '长度', 300.0 / 25.4),
        Options::Field.new(:output, '输出', :points, { points: '参考点', split: '打断边' })
      ].freeze

      def initialize(model)
        super(model, 'Divide', FIELDS)
      end

      def enableVCB?
        !@selecting
      end

      protected

      def applicable?(item)
        Ops::CurveInput.applicable?(item)
      end

      def selection_hint
        '请选择要等分的边链或曲线'
      end

      def hint
        @options[:mode] == :count ? "按 #{@options[:count]} 段等分，输入段数或回车" :
                                    "按 #{Units.length(@options[:length])} 分段，输入段长或回车"
      end

      def vcb_label
        @options[:mode] == :count ? '段数' : '段长'
      end

      def process(text)
        by_count = @options[:mode] == :count
        @options.write_number(by_count ? :count : :length, text) unless text.empty?
        options = by_count ? { count: @options[:count] } : { step: @options[:length] }
        deliver(Ops::Divide.run(model, checked_selection, output: @options[:output], **options))
      end
    end

    class Project < Base
      FIELDS = [
        Options::Field.new(:direction, '方向', :axes, { axes: '当前坐标轴Z', view: '视线方向' }),
        Options::Field.new(:output, '输出', :group, { group: '新群组', imprint: '印到面上' }),
        Options::Field.new(:delete, '删除输入', false, Options::YES_NO)
      ].freeze

      def initialize(model)
        super(model, 'Project', FIELDS)
      end

      protected

      def initial_selection?
        true
      end

      def applicable?(item)
        @sources ? Ops::Project.target?(item) : Ops::CurveInput.applicable?(item)
      end

      def selection_hint
        @sources ? '请选择目标面、群组或组件' : '请选择要投影的边链或曲线'
      end

      def selection_ready
        if @sources
          targets = checked_selection
          deliver(Ops::Project.run(model, @sources, targets, direction: @options[:direction],
                                   output: @options[:output], delete_input: @options[:delete]))
        else
          @sources = checked_selection
          model.selection.clear
          @selecting = true
          publish
        end
      rescue StandardError
        @selecting = true
        raise
      end

      def process(_text)
        selection_ready
      end
    end

    class Fillet < Preview
      FIELDS = [
        Options::Field.new(:radius, '半径', 0.0),
        Options::Field.new(:segments, '每90°分段', 6, nil, :integer)
      ].freeze

      def initialize(model)
        super(model, 'Fillet', FIELDS)
      end

      def enableVCB?
        true
      end

      protected

      def initial_selection?
        false
      end

      def vcb_label
        '圆角半径'
      end

      def hint
        @first ? '点击第二条边靠近要处理的一端' : '点击第一条边靠近要处理的一端'
      end

      def settings
        { radius: @options[:radius], segments: @options[:segments] }
      end

      def process(text)
        @options.write_number(:radius, text) unless text.empty?
        publish
      end

      def preview_at(x, y, view)
        picked = edge_pick(x, y, view)
        return [] unless picked

        edge, point = picked
        return [endpoint_marker(edge, point)] unless @first
        return [endpoint_marker(*@first)] if edge == @first.first

        plan = Ops::Fillet.plan(context, *@first, edge, point, **settings)
        [[plan.ends.first] + plan.samples + [plan.ends.last]]
      end

      def endpoint_marker(edge, point)
        tip, far = Ops::EdgeEdits.oriented(edge, point)
        [tip, tip + (far - tip) * 0.35]
      end

      def picked_target(x, y, view)
        picked = edge_pick(x, y, view)
        return unless picked

        if @first
          deliver(Ops::Fillet.run(model, *@first, *picked, **settings))
        else
          @first = picked
          publish
        end
      rescue StandardError => error
        report_error(error)
      end
    end

    class BoundaryEdit < Preview
      protected

      def initial_selection?
        true
      end

      def applicable?(item)
        Ops::EdgeEdits.boundary?(item)
      end

      def selection_ready
        @boundaries = checked_selection
        publish
      end

      def process(_text)
        raise ArgumentError, hint
      end

      def picked_target(x, y, view)
        picked = target_pick(x, y, view)
        deliver(execute_pick(*picked)) if picked
      rescue StandardError => error
        report_error(error)
      end
    end

    class Trim < BoundaryEdit
      def initialize(model)
        super(model, 'Trim')
      end

      protected

      def selection_hint
        '请选择切割边、曲线或面'
      end

      def hint
        '点击要删除的线段或面的部分'
      end

      def preview_at(x, y, view)
        picked = target_pick(x, y, view)
        return [] unless picked

        if picked.first.is_a?(Sketchup::Face)
          return Ops::TrimFace.preview(context, *picked, @boundaries)
        end

        cut = Ops::Trim.plan(context, *picked, @boundaries)
        direction = cut.b - cut.a
        [[cut.a + direction * cut.low, cut.a + direction * cut.high]]
      end

      def target_pick(x, y, view)
        edge = edge_pick(x, y, view)
        return edge if edge

        picker = view.pick_helper
        picker.do_pick(x, y)
        face = picker.picked_face
        return unless face && !@boundaries.include?(face) && context.selection([face]).any?

        origin, ray = view.pickray(x, y).map { |item| Ops::Context.vec(item) }
        base = Ops::Context.vec(face.vertices.first.position)
        point = Core::Geometry.line_plane(origin, ray, base, Ops::Context.vec(face.normal))
        [face, point] if point
      end

      def execute_pick(target, point)
        Ops::Trim.run(model, target, point, @boundaries)
      end
    end
  end
end

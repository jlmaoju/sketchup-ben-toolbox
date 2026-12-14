# frozen_string_literal: true

require_relative 'base'
require_relative '../ops/set_pt'
require_relative '../ops/join'
require_relative '../ops/measure'

module BenRhinoCmds
  module Tools
    class SetPt < Base
      FIELDS = [
        Options::Field.new(:x, 'X', false, Options::YES_NO),
        Options::Field.new(:y, 'Y', false, Options::YES_NO),
        Options::Field.new(:z, 'Z', true, Options::YES_NO),
        Options::Field.new(:frame, '坐标系', :world, Options::FRAMES)
      ].freeze

      def initialize(model)
        super(model, 'SetPt', FIELDS)
        @point = Sketchup::InputPoint.new
      end

      def enableVCB?
        !@selecting
      end

      def onMouseMove(_flags, x, y, view)
        return if @selecting || !Prompt.active.equal?(self)

        @point.pick(view, x, y)
        view.tooltip = @point.tooltip if @point.valid?
        view.invalidate
      end

      def draw(view)
        @point.draw(view) unless @selecting || !@point.valid?
      end

      protected

      def applicable?(item)
        Ops::SetPt.applicable?(item)
      end

      def selection_hint
        '请选择边、曲线、面或实例'
      end

      def axes
        [:x, :y, :z].each_index.select { |index| @options[[:x, :y, :z][index]] }
      end

      def hint
        return '请先开启至少一个轴' if axes.empty?

        labels = ['X', 'Y', 'Z'].values_at(*axes).join(',')
        "拾取目标点，或输入 #{labels} 坐标" + (axes.size == 2 ? '（也可输入完整 X,Y,Z）' : '')
      end

      def vcb_label
        '目标坐标'
      end

      def process(text)
        return publish if text.empty?

        apply_target(Units.coordinates(text, axes))
      end

      def picked_target(x, y, view)
        @point.pick(view, x, y)
        return unless @point.valid?

        context = Ops::Context.new(model)
        local = @point.position.transform(context.to_local)
        reference = local.transform(context.frame_to_local(@options[:frame]).inverse)
        apply_target(reference.to_a.values_at(*axes).map(&:to_f))
      rescue StandardError => error
        report_error(error)
      end

      def apply_target(target)
        deliver(Ops::SetPt.run(model, checked_selection, axes: axes, target: target, frame: @options[:frame]))
      end
    end

    class Join < Base
      FIELDS = [
        Options::Field.new(:tolerance, '容差', 1.0 / 25.4, nil),
        Options::Field.new(:merge, '合并共线', true, Options::YES_NO)
      ].freeze

      def initialize(model)
        super(model, 'Join', FIELDS)
      end

      def enableVCB?
        !@selecting
      end

      protected

      def applicable?(item)
        Ops::Join.applicable?(item)
      end

      def selection_hint
        '请选择边、曲线或面'
      end

      def hint
        "容差 #{Units.length(@options[:tolerance])}，输入长度可更新容差，回车合并"
      end

      def vcb_label
        '容差'
      end

      def process(text)
        unless text.empty?
          @options.write_number(:tolerance, text)
          return publish
        end

        deliver(Ops::Join.run(model, checked_selection, tolerance: @options[:tolerance],
                              merge_collinear: @options[:merge]))
      end
    end

    class BoundingBox < Base
      FIELDS = [
        Options::Field.new(:frame, '坐标系', :world, Options::FRAMES),
        Options::Field.new(:output, '输出', :solid, Options::OUTPUTS),
        Options::Field.new(:individual, '逐个', false, Options::YES_NO)
      ].freeze

      def initialize(model)
        super(model, 'BoundingBox', FIELDS)
      end

      protected

      def applicable?(item)
        item.is_a?(Sketchup::Drawingelement) || item.is_a?(Sketchup::Curve)
      end

      def selection_hint
        '请选择要计算包围盒的对象'
      end

      def hint
        '调整选项后，回车创建包围盒'
      end

      def process(text)
        raise ArgumentError, hint unless text.empty?

        deliver(Ops::BoundingBox.run(model, checked_selection, frame: @options[:frame],
                                    output: @options[:output], individual: @options[:individual]), modal: true)
      end
    end

    class Measure < Base
      def initialize(model, name, op, entity_type, label)
        super(model, name)
        @op, @entity_type, @label = op, entity_type, label
      end

      def preselected_result
        items = selected
        @op.run(model, items) unless items.empty?
      end

      protected

      def applicable?(item)
        item.is_a?(@entity_type) || (@name == 'Length' && item.is_a?(Sketchup::Curve)) || Ops::Context.instance?(item)
      end

      def selection_hint
        "请选择#{@label}或包含#{@label}的实例"
      end

      def hint
        '回车测量'
      end

      def selection_ready
        process('')
      end

      def process(text)
        raise ArgumentError, hint unless text.empty?

        deliver(@op.run(model, checked_selection), modal: true)
      end
    end
  end
end

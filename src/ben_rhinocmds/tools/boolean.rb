# frozen_string_literal: true

require_relative 'base'
require_relative '../ops/boolean'

module BenRhinoCmds
  module Tools
    class Boolean < Base
      CUTTERS = Options::Field.new(:keep_cutters, '保留切割体', true, Options::YES_NO).freeze
      FIELDS = [
        Options::Field.new(:hide_retained, '隐藏保留的物体', true, Options::YES_NO),
        Options::Field.new(:keep_originals, '保留原物体', false, Options::YES_NO)
      ].freeze

      def initialize(model, operation)
        Ops::Boolean.require_solid_tools!(operation)
        @operation = operation
        fields = operation == :subtract ? [CUTTERS] + FIELDS : FIELDS
        super(model, Ops::Boolean::NAMES.fetch(operation), fields)
      end

      protected

      def initial_selection?
        true
      end

      def applicable?(item)
        item.is_a?(Sketchup::Drawingelement)
      end

      def selection_hint
        return '请选至少两个实体' unless @operation == :subtract

        @targets ? '请选择切割体，也可用「选择切割体」' : '请选择被切体'
      end

      def selection_ready
        items = checked_selection
        if @operation == :subtract && !@targets
          Ops::Boolean.validate!(model, items, @operation)
          @targets = items
          model.selection.clear
          @selecting = true
          publish
          return
        end

        settings = { hide_retained: @options[:hide_retained], keep_originals: @options[:keep_originals] }
        if @targets
          settings[:cutters] = items
          settings[:keep_cutters] = @options[:keep_cutters]
        end
        deliver(Ops::Boolean.run(model, @operation, @targets || items, **settings))
      rescue StandardError
        @selecting = true
        raise
      end
    end
  end
end

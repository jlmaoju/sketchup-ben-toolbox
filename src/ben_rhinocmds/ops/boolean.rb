# frozen_string_literal: true

require 'time'
require_relative 'context'

module BenRhinoCmds
  module Ops
    module Boolean
      NAMES = { union: 'BooleanUnion', subtract: 'BooleanDifference', intersect: 'BooleanIntersection' }.freeze
      CUTTER_TAG = 'Ben-布尔切割体'
      ORIGINAL_TAG = 'Ben-布尔原物体'
      DICTIONARY = 'BenBoolean'

      module_function

      def require_solid_tools!(operation)
        unless Sketchup.is_pro? && Sketchup::Group.method_defined?(operation) &&
               Sketchup::ComponentInstance.method_defined?(operation)
          raise ArgumentError, '此命令需要支持实体工具的 SketchUp Pro'
        end
      end

      def validate!(model, items, operation)
        require_solid_tools!(operation)
        unless Context.new(model).selection(items).size == items.uniq.size
          raise ArgumentError, '请选择当前编辑上下文中的对象'
        end

        invalid = items.uniq.reject { |item| solid?(item) }
        reject_selection(model, invalid, "#{invalid.size} 个对象不是实体") unless invalid.empty?
        locked = items.uniq.select(&:locked?)
        reject_selection(model, locked, "#{locked.size} 个实体已锁定，请先解锁") unless locked.empty?
      end

      def run(model, operation, objects, cutters: [], keep_cutters: operation == :subtract,
              hide_retained: true, keep_originals: false)
        name = NAMES.fetch(operation)
        targets = objects.to_a.uniq
        cutters = cutters.to_a.uniq
        operands = (targets + cutters).uniq
        validate!(model, operands, operation)
        if operation == :subtract
          raise ArgumentError, '请分别选择至少一个被切体和一个切割体' if targets.empty? || cutters.empty?
          raise ArgumentError, '同一实体不能同时用作被切体与切割体' if (targets & cutters).any?
        else
          raise ArgumentError, '并集和交集至少需要两个实体' if targets.size < 2
          raise ArgumentError, '并集和交集只接收一组选中的实体' unless cutters.empty?
        end

        entities = model.active_entities
        appearances = targets.map { |item| [display_name(item), item.layer, item.material] }
        target_refs = targets.map { |item| [display_name(item), item.persistent_id] }
        components = operands.count { |item| item.is_a?(Sketchup::ComponentInstance) }
        Ops.operation(model, name) do
          stamp = Time.now.utc.iso8601
          saved_cutters = keep_cutters ? retain(model, cutters, CUTTER_TAG, 'cutter', name, stamp, target_refs, hide_retained) : []
          saved_originals =
            if keep_originals
              retain(model, targets, ORIGINAL_TAG, 'original', name, stamp, target_refs, hide_retained)
            else
              []
            end

          groups = if operation == :subtract
                     results = targets.zip(appearances).map do |target, appearance|
                       result = subtract_all(entities, target, cutters)
                       inherit(result, appearance) unless result.equal?(target)
                       result
                     end
                     cutters.each(&:erase!)
                     results
                   else
                     result = targets.reduce { |left, right| combine(entities, operation, left, right) }
                     [inherit(result, appearances.first)]
                   end
          summary = "#{name}：处理 #{operands.size} 个实体，结果 #{groups.size} 项"
          summary += "，保留 #{saved_cutters.size} 个切割体" if keep_cutters
          summary += "，保留 #{saved_originals.size} 个原物体" if keep_originals
          summary += "；含 #{components} 个组件实例，布尔生成的结果为群组" if components.positive?
          Result.new(summary: summary, data: { groups: groups, cutters: saved_cutters, originals: saved_originals })
        end
      end

      def toggle_cutters(model)
        tag = model.layers[CUTTER_TAG]
        return Result.new(summary: '模型中没有布尔切割体标签') unless tag

        visible = Ops.operation(model, '显示/隐藏切割体') do
          tag.visible = !tag.visible?
          tag.visible?
        end
        Result.new(summary: "切割体标签已#{visible ? '显示' : '隐藏'}")
      end

      def select_cutters(model)
        tag = model.layers[CUTTER_TAG]
        return Result.new(summary: '模型中没有布尔切割体标签', data: { cutters: [] }) unless tag

        cutters = model.active_entities.select do |item|
          Context.instance?(item) && item.layer == tag && item.get_attribute(DICTIONARY, 'role') == 'cutter'
        end
        selection = model.selection
        selection.clear
        selection.add(cutters) unless cutters.empty?
        revealed = selection.size < cutters.size && !tag.visible?
        if revealed
          Ops.operation(model, '选择切割体') { tag.visible = true }
          selection.add(cutters)
        end
        summary = "当前编辑上下文选中 #{selection.size} 个切割体"
        summary += '，已显示切割体标签' if revealed
        Result.new(summary: summary, data: { cutters: selection.to_a })
      end

      def solid?(item)
        Context.instance?(item) && item.manifold? && item.volume.abs.positive?
      end
      private_class_method :solid?

      def reject_selection(model, items, message)
        model.selection.clear
        model.selection.add(items)
        raise ArgumentError, message
      end
      private_class_method :reject_selection

      def display_name(item)
        name = item.name
        name.empty? && item.is_a?(Sketchup::ComponentInstance) ? item.definition.name : name
      end
      private_class_method :display_name

      def inherit(item, appearance)
        item.name, item.layer, item.material = appearance
        item
      end
      private_class_method :inherit

      def duplicate(entities, source)
        copy = entities.add_instance(source.definition, source.transformation)
        copy.make_unique
        copy
      end
      private_class_method :duplicate

      def retain(model, sources, tag_name, role, operation, stamp, targets, hidden)
        return [] if sources.empty?

        tag = model.layers[tag_name] || model.layers.add(tag_name)
        copies = sources.map do |source|
          copy = duplicate(model.active_entities, source)
          inherit(copy, [display_name(source), tag, source.material])
          attributes = {
            'role' => role, 'operation' => operation, 'time' => stamp,
            'source_name' => display_name(source), 'source_persistent_id' => source.persistent_id,
            'target_names' => targets.map(&:first), 'target_persistent_ids' => targets.map(&:last)
          }
          attributes.each { |key, value| copy.set_attribute(DICTIONARY, key, value) }
          copy
        end
        tag.visible = !hidden
        copies
      end
      private_class_method :retain

      def subtract_all(entities, target, cutters)
        cutters.reduce(target) do |remaining, cutter|
          next remaining unless bounds_overlap?(remaining.bounds, cutter.bounds)

          # The native receiver is the cutter. The argument is the target.
          # Each call consumes its operands, so each target gets its own working copy.
          combine(entities, :subtract, duplicate(entities, cutter), remaining)
        end
      end
      private_class_method :subtract_all

      def bounds_overlap?(first, second)
        a, b = first.min.to_a, first.max.to_a
        c, d = second.min.to_a, second.max.to_a
        3.times.all? { |axis| a[axis] < d[axis] && c[axis] < b[axis] }
      end
      private_class_method :bounds_overlap?

      def combine(entities, operation, left, right)
        left.make_unique
        right.make_unique
        result = left.public_send(operation, right)
        unless result.is_a?(Sketchup::Group) && result.valid? && result.parent == entities.parent && solid?(result)
          raise ArgumentError, '布尔运算未产生有效实体（结果可能为空），已撤销本次运算'
        end

        result
      end
      private_class_method :combine
    end
  end
end

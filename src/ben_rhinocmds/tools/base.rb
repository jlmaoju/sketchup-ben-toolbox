# frozen_string_literal: true

require_relative '../options'
require_relative '../ops/context'

module BenRhinoCmds
  module Tools
    class Base
      ViewportInput = Struct.new(:action)

      attr_reader :model

      def initialize(model, name, fields = [])
        @model = model
        @name = name
        @options = Options.new(name, fields)
      end

      def activate
        @context = model.active_entities
        @selecting = initial_selection?
        @viewport_input = nil
        Prompt.start(self)
        track_viewport_input(:transition) if @startup_confirmed
        @startup_confirmed = false
        publish
      end

      def confirm_start
        return true if @options.empty?

        @startup_confirmed = @options.inputbox
      end

      def deactivate(view)
        @viewport_input = nil
        if Prompt.tool.equal?(self)
          Prompt.clear(self)
          Prompt.status("#{@name}：已取消（工具被切换）")
        end
        view.invalidate
      end

      def resume(_view)
        publish if Prompt.active.equal?(self)
      end

      def selected
        model.selection.to_a.select { |item| applicable?(item) }
      end

      def onLButtonDown(_flags, x, y, view)
        return unless available?

        if @selecting
          picker = view.pick_helper
          picker.do_pick(x, y)
          pick_selection(picker, view)
        else
          track_viewport_input(:transition)
          picked_target(x, y, view)
        end
      end

      def onReturn(_view)
        return unless available? && !@viewport_input

        if enableVCB?
          # A text callback for the same Return takes priority in a VCB phase.
          track_viewport_input(:return)
        else
          # SketchUp checks enableVCB? after onReturn. Advance synchronously
          # so the next phase can receive new measurement input immediately.
          track_viewport_input(:handled)
          submit('')
        end
        nil
      end

      def enableVCB?
        false
      end

      def onUserText(text, _view)
        return unless available? && enableVCB? && !text.strip.empty?
        return if @viewport_input && @viewport_input.action != :return

        track_viewport_input(:handled)
        submit(text)
      end

      def onCancel(reason, _view)
        cancel if reason == 0 || reason == 2
      end

      def getMenu(menu, _flags = nil, _x = nil, _y = nil, _view = nil)
        # SketchUp 2026 on Mac uses the return value to decide whether to show the custom menu.
        return nil if @options.empty?

        menu.add_item('选项…') { show_options }
        true
      end

      def show_options
        return unless available?
        return Prompt.status("#{@name}：没有可修改的选项") if @options.empty?

        @options.inputbox
        return unless available?

        track_viewport_input(:transition)
        publish
        Sketchup.focus
      rescue StandardError => error
        report_error(error)
      end

      def cancel
        return unless Prompt.active.equal?(self)

        finish
        Prompt.status("#{@name}：已取消")
      end

      protected

      def pick_selection(picker, _view)
        item = picker.best_picked
        return unless item

        unless applicable?(item)
          if Ops::Context.instance?(item)
            name = item.name
            name = item.definition.name if name.empty?
            Prompt.status("点到的是群组/组件「#{name}」，请双击进入编辑后再选")
          end
          return
        end

        selection = model.selection
        items = item.is_a?(Sketchup::Edge) && item.curve ? item.curve.edges : [item]
        if items.all? { |member| selection.contains?(member) }
          selection.remove(items)
        else
          selection.add(items)
        end
        publish
      end

      def submit(text)
        return unless available?

        if @selecting && text.empty?
          raise ArgumentError, '请先选择对象，再回车' if selected.empty?

          track_viewport_input(:transition)
          @selecting = false
          selection_ready
        else
          process(text)
        end
      rescue StandardError => error
        report_error(error)
      end

      def track_viewport_input(action)
        if @viewport_input
          @viewport_input.action = action
          return
        end

        event = @viewport_input = ViewportInput.new(action)
        UI.start_timer(0, false) do
          next unless @viewport_input.equal?(event)

          if event.action == :transition
            Prompt.clear_vcb_value if available?
          else
            @viewport_input = nil
            submit('') if event.action == :return && available?
          end
        ensure
          @viewport_input = nil if @viewport_input.equal?(event)
        end
      end

      def initial_selection?
        selected.empty?
      end

      def report_error(error)
        Prompt.status("#{@name}：#{error.message}")
      end

      def available?
        return false unless Prompt.active.equal?(self)
        return true if @context == model.active_entities

        finish
        Prompt.status("#{@name}：编辑上下文已变化，请重新启动命令")
        false
      end

      def checked_selection
        items = selected
        if items.empty?
          @selecting = true
          publish
          raise ArgumentError, '请选择对象，再回车'
        end

        items
      end

      def selection_ready
        publish
      end

      def publish
        message = if @selecting
                    "#{@name}：#{selection_hint}，已选 #{selected.size} 项，回车确认"
                  else
                    "#{@name}：#{hint}"
                  end
        message += " ｜ #{@options.summary}（右键 > 选项）" unless @options.empty?
        Prompt.prompt(self, message, vcb: enableVCB? ? vcb_label : '')
      end

      def vcb_label
        ''
      end

      def picked_target(_x, _y, _view)
      end

      def deliver(result, modal: false)
        finish
        Prompt.result(result.summary, modal: modal)
      end

      def finish
        @viewport_input = nil
        Prompt.clear(self)
        model.select_tool(nil)
      end
    end
  end
end

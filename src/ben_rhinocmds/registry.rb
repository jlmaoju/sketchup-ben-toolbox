# frozen_string_literal: true

module BenRhinoCmds
  module Registry
    COMMANDS = {
      'SetPt' => ->(model) { Tools::SetPt.new(model) },
      'Join' => ->(model) { Tools::Join.new(model) },
      'BoundingBox' => ->(model) { Tools::BoundingBox.new(model) },
      'Length' => ->(model) { Tools::Measure.new(model, 'Length', Ops::Length, Sketchup::Edge, '边／曲线') },
      'Area' => ->(model) { Tools::Measure.new(model, 'Area', Ops::Area, Sketchup::Face, '面') },
      'Offset' => ->(model) { Tools::Offset.new(model) },
      'Project' => ->(model) { Tools::Project.new(model) },
      'Divide' => ->(model) { Tools::Divide.new(model) },
      'Fillet' => ->(model) { Tools::Fillet.new(model) },
      'Trim' => ->(model) { Tools::Trim.new(model) },
      'ExtrudeCrv' => ->(model) { Tools::Extrude.new(model, 'ExtrudeCrv', Ops::ExtrudeCrv, surfaces: false) },
      'ExtrudeSrf' => ->(model) { Tools::Extrude.new(model, 'ExtrudeSrf', Ops::ExtrudeSrf, surfaces: true) },
      'BooleanUnion' => ->(model) { Tools::Boolean.new(model, :union) },
      'BooleanDifference' => ->(model) { Tools::Boolean.new(model, :subtract) },
      'BooleanIntersection' => ->(model) { Tools::Boolean.new(model, :intersect) }
    }.freeze
    ACTIONS = {
      '显示/隐藏切割体' => :toggle_cutters,
      '选择切割体' => :select_cutters
    }.freeze

    def self.run(name)
      show_on_start = Options.toolbox[:show_on_start]
      model = Sketchup.active_model
      raise '请先打开模型' unless model

      if (action = ACTIONS[name])
        result = Ops::Boolean.public_send(action, model)
        Sketchup.focus
        Prompt.result(result.summary)
        return true
      end

      Prompt.active&.cancel
      tool = COMMANDS.fetch(name).call(model)
      if show_on_start && !tool.confirm_start
        Sketchup.focus
        Prompt.status("#{name}：已取消")
        return false
      end

      result = tool.preselected_result if tool.respond_to?(:preselected_result)
      if result
        Prompt.result(result.summary, modal: true)
      else
        model.select_tool(tool)
      end
      Sketchup.focus
      true
    rescue StandardError => error
      Prompt.status("#{name}：#{error.message}")
      false
    end
  end
end

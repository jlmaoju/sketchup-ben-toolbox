# frozen_string_literal: true

module BenRhinoCmds
  module Prompt
    class << self
      attr_reader :tool

      def start(tool)
        @tool = tool
      end

      def active
        return unless @tool

        @tool if @tool.model == Sketchup.active_model
      end

      def prompt(tool, message, vcb: '')
        return unless active.equal?(tool)

        status(message)
        Sketchup.vcb_label = vcb
        clear_vcb_value
      end

      def clear(tool)
        return unless @tool.equal?(tool)

        @tool = nil
        Sketchup.vcb_label = ''
        clear_vcb_value
      end

      def clear_vcb_value
        Sketchup.vcb_value = ''
      end

      def result(message, modal: false)
        status(message)
        UI.messagebox(message) if modal
      end

      def status(message)
        Sketchup.status_text = message
      end
    end
  end
end

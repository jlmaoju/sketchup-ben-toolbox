# frozen_string_literal: true

require_relative 'ui/prompt'
require_relative 'tools/commands'
require_relative 'tools/curve_commands'
require_relative 'tools/extrude_commands'
require_relative 'tools/boolean'
require_relative 'registry'
require_relative 'ui/controls'

module BenRhinoCmds
  Controls.install_once
end

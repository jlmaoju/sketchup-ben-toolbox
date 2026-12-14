# frozen_string_literal: true

require 'sketchup.rb'
require 'extensions.rb'

module BenRhinoCmds
  unless file_loaded?(__FILE__)
    extension = SketchupExtension.new('Ben 工具箱', 'ben_rhinocmds/main')
    extension.creator = 'Ben'
    extension.version = '0.7.0'
    extension.description = '建模、编辑、测量和实体布尔工具。'
    extension.copyright = '© 2026 Ben'
    Sketchup.register_extension(extension, true)
    file_loaded(__FILE__)
  end
end

# frozen_string_literal: true

module BenRhinoCmds
  module Controls
    TITLE = 'Ben 工具箱'
    LOAD_KEY = 'ben_rhinocmds/toolbox_ui'
    LEGACY_LOAD_KEYS = %w[ben_rhinocmds/toolbox_ui_0_5 ben_rhinocmds/toolbox_ui_0_6].freeze
    ICONS = File.expand_path('../icons', __dir__)
    LABELS = {
      'SetPt' => ['设置点坐标', '沿选定坐标轴对齐顶点或实例。'],
      'Join' => ['连接曲线', '闭合容差内的间隙并焊接选中边。'],
      'BoundingBox' => ['创建包围盒', '为选择创建实体或线框包围盒。'],
      'Length' => ['测量长度', '计算选中边、曲线或实例中边的总长度。'],
      'Area' => ['测量面积', '计算选中面或实例中面的总面积。'],
      'Offset' => ['偏移曲线', '按指定距离偏移边链或曲线。'],
      'Project' => ['投影曲线', '把曲线投影到面、群组或组件上。'],
      'Divide' => ['等分曲线', '沿曲线按段数或段长创建分点。'],
      'Fillet' => ['创建圆角', '连接两条边，生成指定半径的圆角。'],
      'Trim' => ['修剪边或面', '按切割对象删除点中的线段或面区域。'],
      'ExtrudeCrv' => ['拉伸曲线', '沿指定方向拉伸曲线并可对闭合轮廓封口。'],
      'ExtrudeSrf' => ['拉伸曲面', '沿法线或指定方向拉伸选中的面。'],
      'BooleanUnion' => ['实体并集', '合并两个或更多实体。'],
      'BooleanDifference' => ['实体差集', '从每个被切体减去全部切割体。'],
      'BooleanIntersection' => ['实体交集', '保留选中实体的公共部分。'],
      '显示/隐藏切割体' => ['显示/隐藏切割体', '切换 Ben-布尔切割体 标签的可见性。', 'toggle_cutters'],
      '选择切割体' => ['选择切割体', '选中当前编辑上下文中的切割体副本。', 'select_cutters']
    }.freeze

    class << self
      def install_once
        return if file_loaded?(LOAD_KEY)

        # Keep a single menu and toolbar when an older version is already loaded.
        install unless LEGACY_LOAD_KEYS.any? { |key| file_loaded?(key) }
        file_loaded(LOAD_KEY)
      end

      def install
        menu = UI.menu('Extensions').add_submenu(TITLE)
        @toolbar = UI::Toolbar.new(TITLE)
        (Registry::COMMANDS.keys + Registry::ACTIONS.keys).each do |name|
          item = toolbox_command(name)
          menu.add_item(item)
          @toolbar.add_item(item)
        end

        menu.add_separator
        menu.add_item('设置…') { ::BenRhinoCmds::Controls.show_settings }
        options = toolbar_command('当前命令选项', 'current_options', '当前命令选项',
                                  '修改正在运行的工具的选项。') { ::BenRhinoCmds::Controls.show_current_options }
        @toolbar.add_separator
        @toolbar.add_item(options)
        @toolbar.get_last_state == TB_NEVER_SHOWN ? @toolbar.show : @toolbar.restore
      end

      def show_settings
        settings = Options.toolbox
        return unless settings.inputbox

        Prompt.status("Ben 工具箱：#{settings.summary}")
      end

      def show_current_options
        tool = Prompt.active
        if tool
          tool.show_options
        else
          Prompt.status('请先启动 Ben 工具箱的命令，再修改选项。')
        end
      end

      private

      def toolbox_command(name)
        label, status, icon = LABELS.fetch(name)
        tooltip = label == name ? name : "#{name} #{label}"
        toolbar_command(name, icon || name.downcase, tooltip, status) { ::BenRhinoCmds::Registry.run(name) }
      end

      def toolbar_command(name, icon, tooltip, status, &action)
        item = UI::Command.new(name, &action)
        extension = Sketchup.platform == :platform_osx ? 'pdf' : 'svg'
        path = File.join(ICONS, "#{icon}.#{extension}")
        item.small_icon = path
        item.large_icon = path
        item.tooltip = tooltip
        item.status_bar_text = status
        item
      end
    end
  end
end

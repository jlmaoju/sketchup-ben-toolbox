# frozen_string_literal: true

require 'fileutils'
require 'json'
require 'tempfile'

module BenToolboxDemo
  class Renderer
    unless const_defined?(:WIDTH, false)
      WIDTH = 1600
      HEIGHT = 1000
    end
    # Refresh these when the updated script is loaded in the same Ruby console.
    remove_const(:DEMOS) if const_defined?(:DEMOS, false)
    DEMOS = %w[hero offset fillet trim extrudecrv extrudesrf project divide setpt boundingbox
               join length area union intersection cutters].freeze
    remove_const(:COLORS) if const_defined?(:COLORS, false)
    COLORS = {
      input: [50, 96, 139], surface: [193, 212, 229], guide: [136, 156, 173],
      result: [221, 100, 40], cutter: [118, 100, 172], selected: [0, 156, 137]
    }.freeze
    STEP_HOLD_MS = 1200 unless const_defined?(:STEP_HOLD_MS, false)

    def run(out, only)
      @model = Sketchup.active_model
      check_model(first_run: true)
      check_plugin
      names = only.nil? ? DEMOS : only
      unless names.is_a?(Array) && !names.empty? && (names - DEMOS).empty?
        raise ArgumentError, "请用演示目录名设置 $tbx_demo_only，可选 #{DEMOS.join(', ')}"
      end

      @out = File.expand_path(out)
      FileUtils.mkdir_p(@out)
      @report = load_report
      @view = @model.active_view
      @materials = {}
      edit('设置专用演示模型', first_run: true) do
        @model.set_attribute('tbx_demo', 'marker', true)
        clear_geometry
        @model.axes.set(p(0, 0), Geom::Vector3d.new(1, 0, 0),
                        Geom::Vector3d.new(0, 1, 0), Geom::Vector3d.new(0, 0, 1))
        setup_style
      end

      names = names.uniq
      names.each { |name| @report['demos'][name] = entry('pending', [], 0.0) }
      save_report
      names.each { |name| render_demo(name) }
      puts "Ben 工具箱演示报告：#{File.join(@out, 'result.json')}"
      @report
    end

    private

    def ops
      BenRhinoCmds::Ops
    end

    def check_plugin
      required = %i[Offset ExtrudeCrv ExtrudeSrf Boolean Fillet Trim TrimFace Project Divide SetPt BoundingBox Join Length Area]
      unless defined?(BenRhinoCmds::Ops) && required.all? { |name| ops.const_defined?(name, false) && ops.const_get(name).respond_to?(:run) }
        raise '请先加载 Ben 工具箱 0.7.0，再运行演示脚本'
      end
      unless ops::Offset.respond_to?(:plan) && ops::Offset.respond_to?(:add_curve) &&
             ops::ExtrudeSrf::FacePick.respond_to?(:from_path)
        raise '当前插件缺少演示需要的 Offset 或 ExtrudeSrf 接口'
      end
      unless ops::Boolean.respond_to?(:toggle_cutters) && ops::Boolean.respond_to?(:select_cutters)
        raise '当前插件缺少切割体管理接口'
      end
    end

    def check_model(first_run: false)
      unless @model && Sketchup.active_model == @model && @model.path.empty? && @model.active_path.nil?
        raise '演示只允许在未保存且处于模型根层级的活动模型中运行'
      end
      return if @model.get_attribute('tbx_demo', 'marker') == true
      return if first_run && !@model.modified?

      raise '请先新建一个空白模型，或切回带 tbx_demo 标记的未保存演示模型'
    end

    # Each plugin runner starts and commits its own operation.
    def edit(name, first_run: false)
      check_model(first_run: first_run)
      started = @model.start_operation("Ben 演示：#{name}", true)
      raise "无法开启演示事务：#{name}" unless started

      value = yield
      raise "无法提交演示事务：#{name}" unless @model.commit_operation

      value
    rescue StandardError
      @model.abort_operation if started
      raise
    end

    def entities
      @model.entities
    end

    def clear_geometry
      @model.selection.clear
      entities.clear! unless entities.to_a.empty?
      raise '未能清空演示模型的根层级' unless entities.to_a.empty?
    end

    def setup_style
      options = @model.rendering_options
      white = Sketchup::Color.new(255, 255, 255)
      desired = {
        'BackgroundColor' => white, 'SkyColor' => white, 'GroundColor' => white,
        'DisplaySketchAxes' => false, 'DrawGround' => false, 'DrawHorizon' => false,
        'DrawEdges' => true, 'DrawBackEdges' => false, 'DisplayColorByLayer' => false,
        'DrawSilhouettes' => false, 'DrawHidden' => false,
        'ROPDrawHiddenGeometry' => false, 'ROPDrawHiddenObjects' => false,
        'EdgeColorMode' => 1, 'DrawProfiles' => true, 'ProfileWidth' => 3
      }
      keys = options.keys
      desired.each { |key, value| options[key] = value if keys.include?(key) }
      @model.shadow_info['DisplayShadows'] = false
    end

    def load_report
      path = File.join(@out, 'result.json')
      if File.file?(path)
        previous = JSON.parse(File.read(path))
        if previous['version'] == 1 && previous['width'] == WIDTH && previous['height'] == HEIGHT &&
           previous['demos'].is_a?(Hash)
          return previous
        end
        raise "不兼容的演示报告，请改用新的输出目录：#{path}"
      end

      { 'version' => 1, 'width' => WIDTH, 'height' => HEIGHT, 'demos' => {} }
    end

    def save_report
      Tempfile.create(['tbx-result-', '.tmp'], @out) do |file|
        file.write(JSON.pretty_generate(@report) + "\n")
        file.close
        File.rename(file.path, File.join(@out, 'result.json'))
      end
    end

    def entry(status, frames, seconds, error = nil)
      { 'status' => status, 'frame_count' => frames.length, 'elapsed_seconds' => seconds.round(3),
        'frames' => frames, 'error' => error }
    end

    def error_info(error)
      { 'class' => error.class.name, 'message' => error.message, 'backtrace' => error.backtrace }
    end

    def clear_frame_files(folder)
      raise "演示帧目录不能是符号链接：#{folder}" if File.symlink?(folder)

      FileUtils.mkdir_p(folder)
      Dir.each_child(folder) do |name|
        next unless name.match?(/\A[0-9]{4,}\.png\z/)

        path = File.join(folder, name)
        File.unlink(path) if File.symlink?(path) || File.file?(path)
      end
    end

    def render_demo(name)
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      @frames = []
      @folder = File.join(@out, name)
      error = nil
      begin
        check_model
        clear_frame_files(@folder)
        send("demo_#{name}")
        raise '没有输出帧' if @frames.empty?
      rescue StandardError => exception
        error = error_info(exception)
      ensure
        begin
          check_model
          edit('清理场景') { clear_geometry }
        rescue StandardError => exception
          cleanup_error = error_info(exception)
          error = error ? error.merge('cleanup' => cleanup_error) : cleanup_error
        end
      end
      elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
      @report['demos'][name] = entry(error ? 'error' : 'ok', @frames, elapsed, error)
      save_report
      detail = error ? "（#{error['message']}）" : ''
      puts "#{name}: #{@report['demos'][name]['status']}，#{@frames.size} 帧，#{elapsed.round(1)} 秒#{detail}"
    end

    def capture(command, subtitle, duration_ms = 80, rebuild: true)
      check_model
      if rebuild
        @has_strokes = false
        edit('搭建帧') { clear_geometry }
      end
      step_subtitle = yield
      subtitle ||= step_subtitle
      file = format('%04d.png', @frames.length + 1)
      path = File.join(@folder, file)
      @view.refresh
      written = @view.write_image(filename: path, width: WIDTH, height: HEIGHT, antialias: true,
                                  transparent: false, scale_factor: @has_strokes ? 2.0 : 1.0)
      raise "无法写出 #{path}" unless written && File.size?(path)

      @frames << { 'file' => file, 'command' => command, 'subtitle' => subtitle, 'duration_ms' => duration_ms }
    end

    # Fixture dimensions are in millimetres. SketchUp and Ops use inches.
    def inches(mm)
      mm.to_f / 25.4
    end

    def p(x, y, z = 0)
      Geom::Point3d.new(inches(x), inches(y), inches(z))
    end

    def vec(x, y, z = 0)
      ops::Context.vec(p(x, y, z))
    end

    def camera(target:, height:, plan: false, oblique: [5400, -9600, 6100])
      focus = p(*target)
      offset = plan ? p(0, 0, 12000) : p(*oblique)
      eye = focus.offset(Geom::Vector3d.new(*offset.to_a))
      up = plan ? Geom::Vector3d.new(0, 1, 0) : Geom::Vector3d.new(0, 0, 1)
      camera = Sketchup::Camera.new(eye, focus, up, false)
      camera.height = inches(height)
      @view.camera = camera
    end

    def material(role)
      @materials[role] ||= begin
        name = "TBX Demo #{role}"
        item = @model.materials[name] || @model.materials.add(name)
        item.color = Sketchup::Color.new(*COLORS.fetch(role))
        item
      end
    end

    def tint(entity, role)
      entity.material = material(role)
      entity.back_material = material(role) if entity.is_a?(Sketchup::Face)
      entity
    end

    def path(container, points, role = nil)
      edges = container.add_curve(points)
      raise '未能创建演示曲线' unless edges.size == points.size - 1 && edges.all?(&:valid?)

      edges.each { |edge| tint(edge, role) } if role
      edges
    end

    # Use the true edge endpoints for camera-facing strokes. Edge materials
    # alone did not retain their color in the first SketchUp 2026 PNG export.
    # A separate group keeps the strokes out of the plugin's geometry context.
    def draw_strokes(edges, role, to_world: nil, hide_edges: true)
      toward_camera = @view.camera.direction.reverse.normalize
      # A 3.5 px stroke at the 800×500 view size, in the parallel camera's units.
      half_width = @view.camera.height.to_f * 1.75 / 500
      strokes = entities.add_group
      to_strokes = strokes.transformation.inverse
      polygons = []
      strokes.entities.build do |builder|
        edges.each do |edge|
          a, b = edge.vertices.map(&:position)
          a, b = [a, b].map { |point| point.transform(to_world) } if to_world
          across = toward_camera.cross(a.vector_to(b))
          next if across.length < 1e-8

          across = across.normalize
          along = across.cross(toward_camera).normalize
          # Bring the stroke slightly forward so it stays visible on a face.
          start = a.offset(toward_camera, half_width * 2).offset(along.reverse, half_width)
          finish = b.offset(toward_camera, half_width * 2).offset(along, half_width)
          left = across.reverse
          corners = [start.offset(left, half_width), finish.offset(left, half_width),
                     finish.offset(across, half_width), start.offset(across, half_width)]
          polygons << builder.add_face(corners.map { |point| point.transform(to_strokes) })
        end
      end
      polygons.each do |polygon|
        raise '未能绘制演示描边' unless polygon&.valid?

        tint(polygon, role)
        polygon.edges.each { |border| border.hidden = true }
      end
      edges.each { |edge| edge.hidden = true } if hide_edges
      @has_strokes = true
      strokes
    end

    def rectangle(x1, y1, x2, y2, z = 0)
      [p(x1, y1, z), p(x2, y1, z), p(x2, y2, z), p(x1, y2, z)]
    end

    def face(container, points)
      surface = container.add_face(points)
      raise '未能创建演示面' unless surface&.valid?

      surface
    end

    def prism(container, footprint, height, role)
      group = container.add_group
      base = face(group.entities, footprint)
      base.reverse! if base.normal.z.negative?
      base.pushpull(inches(height))
      raise '演示棱柱没有形成实体' unless group.manifold?

      tint(group, role)
    end

    def demo_hero
      camera(target: [-250, 100, 1200], height: 5750)
      command = 'Ben 工具箱'
      center = [p(-3300, -850), p(2550, -850), p(2550, 1500)]
      capture(command, '从一条开放的墙中心线开始', 850) do
        edit('墙中心线') { draw_strokes(path(entities, center), :input) }
      end
      [100, 140, 180].each do |distance|
        time = distance == 180 ? 800 : 80
        capture('Offset', '沿中心线向两侧偏移，用平封口连接两端', time) do
          edit('墙轮廓') { wall_outline(center, distance, show_center: true) }
        end
      end
      [250, 520, 820, 1150, 1520, 1900, 2270, 2560, 2800].each do |height|
        time = height == 2800 ? 560 : 80
        capture('ExtrudeCrv', '将闭合轮廓沿竖向拉伸，封口成墙体', time) do
          extrude_wall(center, height)
        end
      end
      capture('BooleanDifference', '用贯穿墙身的窗洞体作为切割体', 730) do
        extrude_wall(center, 2800)
        edit('窗洞切割体') { window_cutter }
      end
      capture('BooleanDifference', '从墙体减去切割体，得到窗洞') do
        wall = extrude_wall(center, 2800)
        volume = wall.volume
        cutter = edit('窗洞切割体') { window_cutter }
        result = ops::Boolean.run(@model, :subtract, [wall], cutters: [cutter], keep_cutters: false,
                                  keep_originals: false)
        groups = result.data.fetch(:groups)
        unless groups.size == 1 && groups.first.manifold? && groups.first.volume < volume
          raise '差集没有从墙体移除实体体积'
        end
      end
    end

    def wall_outline(center, distance, show_center: false)
      input = path(entities, center)
      outputs = ops::Offset.plan(ops::Context.new(@model), input, distance: inches(distance),
                                 plane: :axes, two_sides: true, cap: :flat)
      raise 'Offset 未得到一个闭合墙轮廓' unless outputs.size == 1 && outputs.first.closed

      # Keep the guide separate from the offset caps where the endpoints touch.
      entities.erase_entities(input)
      edges = ops::Offset.add_curve(entities, outputs.first)
      raise '未能写入闭合墙轮廓' unless edges.size == outputs.first.points.size - 1

      if show_center
        guide = entities.add_group
        draw_strokes(path(guide.entities, center), :input, to_world: guide.transformation)
        draw_strokes(edges, :result)
      end
      edges
    end

    def extrude_wall(center, height)
      outline = edit('准备拉伸轮廓') do
        edges = wall_outline(center, 180)
        # Preserve the sharp wall corners when ExtrudeCrv builds side faces.
        edges.first.explode_curve if edges.first.curve
        edges
      end
      result = ops::ExtrudeCrv.run(@model, outline, distance: inches(height), direction: :axes, cap: true, grouped: true)
      wall = result.data.fetch(:groups).fetch(0)
      edit('墙体着色') do
        entities.erase_entities(outline.select(&:valid?))
        tint(wall, :result)
      end
      wall
    end

    def window_cutter
      prism(entities, rectangle(-1650, -1690, 70, -60, 820), 1350, :cutter)
    end

    def demo_offset
      camera(target: [0, 0, 0], height: 4150, plan: true)
      center = [p(-2650, -850), p(-980, -850), p(40, 730), p(2350, 730)]
      capture('Offset', '选择一条开放折线', 650) do
        edit('偏移输入') { draw_strokes(path(entities, center), :input) }
      end
      [80, 155, 235, 320, 410, 505, 600].each do |distance|
        capture('Offset', '向两侧偏移，外侧转角用圆弧过渡') do
          input = edit('偏移输入') { path(entities, center) }
          result = ops::Offset.run(@model, input, distance: inches(distance), two_sides: true,
                                   cap: :none, plane: :axes, corner: :round)
          raise 'Offset 未输出两条偏移线' unless result.data.fetch(:outputs).size == 2

          edit('偏移着色') do
            draw_strokes(input, :input)
            draw_strokes(result.data.fetch(:edges), :result)
          end
        end
      end
    end

    def demo_fillet
      camera(target: [-100, -50, 0], height: 4800, plan: true)
      corner = p(1050, -1530)
      capture('Fillet', '选取相交的两条边', 650) do
        edit('直角输入') { draw_strokes(path(entities, [p(-2400, -1530), corner, p(1050, 1600)]), :input) }
      end
      [170, 285, 410, 545, 690, 845, 1010, 1180].each do |radius|
        capture('Fillet', '增大半径，在两条直边之间生成相切圆弧') do
          first, second = edit('直角输入') do
            [entities.add_line(p(-2400, -1530), corner), entities.add_line(corner, p(1050, 1600))]
          end
          result = ops::Fillet.run(@model, first, vec(1000, -1530), second, vec(1050, -1480),
                                   radius: inches(radius), segments: 12)
          arc = result.data.fetch(:arc)
          raise 'Fillet 未生成圆弧' if arc.empty?

          edit('圆角着色') do
            draw_strokes(result.data.fetch(:edges) - arc, :input)
            draw_strokes(arc, :result)
          end
        end
      end
    end

    def demo_trim
      camera(target: [0, 0, 0], height: 3850, plan: true)
      center_x = -1690
      circle = Array.new(24) do |index|
        angle = 2 * Math::PI * index / 24
        p(center_x + 620 * Math.cos(angle), -80 + 620 * Math.sin(angle))
      end
      outlines = [circle, rectangle(-580, -760, 540, 610),
                  [p(1050, -500), p(1690, -770), p(2280, -240), p(2000, 650), p(1150, 470)]]
      surface = rings = guides = nil
      capture('Trim', '从一张完整的平面开始', STEP_HOLD_MS) do
        surface = edit('修剪输入') { tint(face(entities, rectangle(-2580, -1370, 2580, 1370)), :surface) }
      end
      capture('Trim', '圆形、矩形和五边形的蓝色边界一起用作切割边', STEP_HOLD_MS, rebuild: false) do
        edit('添加三组切割边') do
          # The builder adds coplanar cutter edges without splitting the input face.
          entities.build do |builder|
            rings = outlines.map do |outline|
              (outline + [outline.first]).each_cons(2).map { |a, b| builder.add_edge(a, b) }
            end
          end
          guides = rings.map { |ring| draw_strokes(ring, :input, hide_edges: false) }
        end
      end
      cutters = rings.flatten
      steps = [
        [vec(center_x, -80), '点圆形内部，留下第一个孔'],
        [vec(-20, -75), '重新执行 Trim，点矩形内部挖出第二个孔'],
        [vec(1640, -70), '复用切割边修剪五边形，共留下三个孔']
      ]
      steps.each_with_index do |(point, subtitle), index|
        capture('Trim', subtitle, STEP_HOLD_MS, rebuild: false) do
          # The tool finishes after each successful pick. Reuse the cutters on the rebuilt face.
          result = ops::Trim.run(@model, surface, point, cutters)
          kept = result.data.fetch(:faces)
          surface = kept.first
          unless kept.size == 1 && surface.loops.size == index + 2 && result.data.fetch(:removed_area).positive? &&
                 cutters.all?(&:valid?)
            raise "Trim 未保留预期的 #{index + 1} 个孔及切割边"
          end

          edit('已完成的孔着色') do
            guides[index].erase!
            draw_strokes(rings[index], :result, hide_edges: false)
          end
        end
      end
    end

    def demo_extrudecrv
      camera(target: [0, 0, 1050], height: 3650)
      endpoints = [p(-2060, -210), p(1840, 360)]
      capture('ExtrudeCrv', '选取一条开放直边', 850) do
        edit('开放直边') { draw_strokes([entities.add_line(*endpoints)], :input) }
      end
      [230, 475, 720, 980, 1260, 1550, 1840, 2150].each do |distance|
        capture('ExtrudeCrv', '沿当前坐标轴 Z 拉伸，直边扫成一张橙色平面', 100) do
          edge = edit('开放直边') { entities.add_line(*endpoints) }
          data = ops::ExtrudeCrv.run(@model, [edge], distance: inches(distance), direction: :axes,
                                    cap: false, grouped: true).data
          groups = data.fetch(:groups)
          faces = groups.fetch(0).entities.grep(Sketchup::Face)
          unless groups.size == 1 && faces.size == 1 && data.fetch(:solids).zero? && edge.valid?
            raise '单条开放直边未拉伸为一张面'
          end

          edit('单线拉伸着色') do
            tint(faces.first, :result)
            draw_strokes([edge], :input)
          end
        end
      end
    end

    def demo_extrudesrf
      camera(target: [35, 0, 1110], height: 5400, oblique: [3000, -10800, 7900])
      capture('ExtrudeSrf', '在嵌套群组内选取蓝色的两个斜面和一个竖直侧面', 950) { nested_extrusion_picks }
      distances = [180, 355, 540, 730, 925, 1130, 1330, 1530]
      distances.each do |distance|
        subtitle = if distance == distances.last
                     '两处斜向上、一处水平，结果都在当前编辑层级'
                   else
                     '三个面各沿自身法线拉伸，橙色结果向不同方向延伸'
                   end
        capture('ExtrudeSrf', subtitle, 100) do
          picks = nested_extrusion_picks
          result = ops::ExtrudeSrf.run(@model, picks, distance: inches(distance), direction: :normal,
                                       cap: true, grouped: true, delete_input: false)
          groups = result.data.fetch(:groups)
          unless groups.size == picks.size && groups.all?(&:manifold?) && picks.all? { |pick| pick.face.valid? }
            raise '面拉伸未形成三个封闭体，或输入面丢失'
          end

          edit('面拉伸着色') do
            groups.each do |group|
              group.entities.grep(Sketchup::Face).each { |surface| tint(surface, :result) }
            end
          end
        end
      end
    end

    def nested_extrusion_picks
      edit('嵌套群组与三个拉伸面') do
        outer = entities.add_group
        left = sloped_block(outer.entities, -3120, -1620, 450, 1550)
        middle = sloped_block(outer.entities, -850, 650, 1450, 450)
        right = prism(outer.entities, rectangle(1750, -620, 2600, 620), 1530, :surface)
        side = right.entities.grep(Sketchup::Face).find { |surface| surface.normal.x > 0.99 }
        raise '未找到朝外的竖直侧面' unless side

        outer.transform!(rotation(-8))
        [left, middle, [right, side]].map do |block, surface|
          tint(surface, :input)
          ops::ExtrudeSrf::FacePick.from_path([outer, block, surface])
        end
      end
    end

    def sloped_block(container, x_min, x_max, low_x_height, high_x_height)
      block = tint(container.add_group, :surface)
      base = rectangle(x_min, -650, x_max, 650)
      top = base.zip([low_x_height, high_x_height, high_x_height, low_x_height]).map do |point, height|
        Geom::Point3d.new(point.x, point.y, inches(height))
      end
      roof = nil
      block.entities.build do |builder|
        builder.add_face(base.reverse)
        base.each_index do |index|
          following = (index + 1) % base.size
          builder.add_face([base[index], base[following], top[following], top[index]])
        end
        roof = builder.add_face(top)
      end
      raise '未能搭建带斜顶的实体' unless roof&.valid? && block.manifold?

      roof.reverse! if roof.normal.z.negative?
      [block, roof]
    end

    def demo_project
      camera(target: [0, 0, 1000], height: 4700)
      capture('Project', '源曲线位于倾斜的目标面上方', STEP_HOLD_MS) do
        source, = projection_inputs
        edit('源曲线着色') { draw_strokes(source, :input) }
      end
      capture('Project', '沿当前坐标轴 Z 投影到斜面，交线以新群组输出', STEP_HOLD_MS) do
        source, surface = projection_inputs
        result = ops::Project.run(@model, source, [surface], direction: :axes, output: :group,
                                   delete_input: false)
        group = result.data.fetch(:group)
        edges = result.data.fetch(:edges)
        raise 'Project 未在目标面上生成交线' unless group&.valid? && !edges.empty?

        edit('投影着色') do
          draw_strokes(source, :input)
          draw_strokes(edges, :result, to_world: group.transformation)
        end
      end
    end

    def projection_inputs
      edit('源曲线和斜面') do
        surface = face(entities, [p(-2300, -1320), p(2300, -1320), p(2300, 1410, 1040), p(-2300, 1410, 1040)])
        source = path(entities, [p(-1680, -650, 2200), p(-620, 660, 2200),
                                 p(540, -420, 2200), p(1600, 700, 2200)])
        [source, tint(surface, :surface)]
      end
    end

    def demo_divide
      camera(target: [0, 0, 0], height: 3850, plan: true)
      points = [p(-2530, -710), p(-1280, 530), p(550, 530), p(2380, -620)]
      capture('Divide', '选择一条由三段组成的开放折线', 650) do
        edit('等分输入') { draw_strokes(path(entities, points), :input) }
      end
      [4, 6, 8, 12].each do |count|
        capture('Divide', "沿折线长度均分为 #{count} 段，标出分点", 440) do
          edges = edit('等分输入') { path(entities, points) }
          result = ops::Divide.run(@model, edges, count: count, output: :points)
          markers = result.data.fetch(:entities)
          raise 'Divide 输出的参考点数量不正确' unless markers.size == count + 1 && markers.all?(&:valid?)

          # Solid dots mark the actual construction-point positions in the PNG.
          edit('标出参考点') do
            draw_strokes(edges, :input)
            dots = entities.add_group
            normal = Geom::Vector3d.new(0, 0, 1)
            markers.each do |marker|
              # Above the blue camera-facing stroke in the plan view.
              center = marker.position.offset(normal, @view.camera.height.to_f * 0.005)
              ring = dots.entities.add_circle(center, normal, inches(64), 12)
              tint(face(dots.entities, ring), :result)
              ring.each { |edge| tint(edge, :result) }
            end
          end
        end
      end
    end

    def demo_setpt
      camera(target: [0, 0, 1600], height: 4900)
      target_mm = 2200
      capture('SetPt', '方体顶面的四个角点高低不同', STEP_HOLD_MS) { setpt_block(:surface) }
      capture('SetPt', '选中组成顶面的两个三角面', STEP_HOLD_MS) { setpt_block(:input) }
      capture('SetPt', "只设置 Z，输入 #{target_mm} mm，四个角点齐平", STEP_HOLD_MS) do
        _block, roof = setpt_flatten(target_mm)
        edit('平顶着色') { roof.each { |surface| tint(surface, :result) } }
      end
      capture('SetPt', '再删掉顶面上的共面分隔线，顶面成为一个完整平面', STEP_HOLD_MS) do
        block, roof = setpt_flatten(target_mm)
        target = inches(target_mm)
        edit('删除共面分隔线') do
          seams = roof.flat_map(&:edges).uniq.select { |edge| (edge.faces & roof).size == 2 }
          block.entities.erase_entities(seams) unless seams.empty?
        end
        faces = block.entities.grep(Sketchup::Face)
        tops = faces.select { |surface| surface.vertices.all? { |vertex| (vertex.position.z - target).abs < 0.001 } }
        unless tops.size == 1 && tops.first.vertices.size == 4 && faces.size == 6 && block.manifold?
          raise '删除分隔线后顶面没有合成一个四边形平面'
        end

        edit('平顶着色') { tint(tops.first, :result) }
      end
    end

    def setpt_flatten(target_mm)
      block, picked = setpt_block(:input)
      target = inches(target_mm)
      result = begin
        # The face inputs must belong to the current edit context.
        @model.active_path = [block]
        ops::SetPt.run(@model, picked, axes: [2], target: [target], frame: :world)
      ensure
        @model.active_path = nil
      end

      faces = block.entities.grep(Sketchup::Face)
      roof = faces.select { |surface| surface.vertices.all? { |vertex| (vertex.position.z - target).abs < 0.001 } }
      sides = faces.count { |surface| surface.normal.z.abs < 0.001 }
      unless result.data.values_at(:vertices, :instances) == [4, 0] && roof.flat_map(&:vertices).uniq.size == 4 &&
             sides == 4 && block.manifold?
        raise 'SetPt 未生成四角齐平、四侧竖直的闭合方体'
      end

      [block, roof]
    end

    def setpt_block(roof_color)
      edit('搭建不规则顶面的方体') do
        block = entities.add_group
        base = rectangle(-1100, -1100, 1100, 1100)
        top = base.zip([3600, 2200, 3250, 2700]).map do |point, height|
          Geom::Point3d.new(point.x, point.y, inches(height))
        end
        roof = []
        block.entities.build do |builder|
          builder.add_face(base.reverse)
          base.each_index do |index|
            following = (index + 1) % base.size
            builder.add_face([base[index], base[following], top[following], top[index]])
          end
          roof << builder.add_face(top.values_at(0, 1, 3))
          roof << builder.add_face(top.values_at(1, 2, 3))
        end
        unless roof.all? { |surface| surface&.valid? } && block.manifold?
          raise 'SetPt 输入没有形成带三角顶面的闭合方体'
        end

        block.entities.grep(Sketchup::Face).each do |surface|
          tint(surface, roof.include?(surface) ? roof_color : :surface)
        end
        [block, roof]
      end
    end

    def demo_boundingbox
      camera(target: [0, 0, 580], height: 4150)
      capture('BoundingBox', '选择旋转过的不规则群组', STEP_HOLD_MS) { bbox_input }
      capture('BoundingBox', '按世界坐标轴生成线框包围盒', STEP_HOLD_MS) do
        input = bbox_input
        result = ops::BoundingBox.run(@model, [input], frame: :world, output: :wire, individual: false)
        box = result.data.fetch(:groups).fetch(0)
        wire = box.entities.grep(Sketchup::Edge)
        raise 'BoundingBox 未生成三维线框' unless wire.size == 12

        edit('包围盒着色') { draw_strokes(wire, :result, to_world: box.transformation) }
      end
    end

    def bbox_input
      edit('旋转群组') do
        solid = prism(entities, [p(-1900, -720), p(1700, -720), p(1700, -10), p(400, -10),
                                 p(400, 780), p(-1900, 780)], 1140, :input)
        solid.transform!(rotation(28))
        solid
      end
    end

    def demo_join
      camera(target: [0, 100, 0], height: 3550, plan: true)
      tolerance = 180
      capture('Join', '两段曲线和一条直边，端点之间留有两处间隙', STEP_HOLD_MS) do
        edit('焊接输入') { draw_strokes(join_input, :input) }
      end
      capture('Join', "选中三段几何，设定 #{tolerance} mm 端点闭合容差", STEP_HOLD_MS) do
        edit('选中焊接输入') do
          edges = join_input
          draw_strokes(edges, :input, hide_edges: false)
          @model.selection.add(edges)
        end
      end
      capture('Join', nil, STEP_HOLD_MS) do
        edges = edit('焊接输入') { join_input }
        result = ops::Join.run(@model, edges, tolerance: inches(tolerance), merge_collinear: false)
        curves = result.data.fetch(:curves)
        gaps = result.data.fetch(:gaps)
        unless curves.size == 1 && curves.first.edges.size == edges.size && gaps == 2
          raise 'Join 未闭合两处间隙并焊成一条连续曲线'
        end

        edit('连续曲线着色') { draw_strokes(curves.first.edges, :result) }
        "闭合 #{gaps} 处间隙，橙色线是一条焊接后的连续曲线"
      end
    end

    def join_input
      first = path(entities, [p(-2450, -650), p(-1830, 240), p(-1100, 240)])
      middle = entities.add_line(p(-930, 240), p(450, 960))
      last = path(entities, [p(610, 960), p(1450, 230), p(2430, -560)])
      first + [middle] + last
    end

    def demo_length
      camera(target: [0, -100, 0], height: 3450, plan: true)
      capture('Length', '输入是一条折线和一条独立直边', STEP_HOLD_MS) do
        edit('测长输入') { draw_strokes(length_input, :input) }
      end
      capture('Length', '选中折线和直边，测量这组边的总长度', STEP_HOLD_MS) do
        edit('选中测长输入') do
          edges = length_input
          draw_strokes(edges, :input, hide_edges: false)
          @model.selection.add(edges)
        end
      end
      capture('Length', nil, STEP_HOLD_MS) do
        edges = edit('选中测长输入') do
          input = length_input
          @model.selection.add(input)
          input
        end
        data = ops::Length.run(@model, @model.selection.to_a).data
        raise 'Length 未测量全部输入边' unless data.fetch(:edges) == edges.size

        edit('已测量的边着色') do
          @model.selection.clear
          draw_strokes(edges, :result)
        end
        format('橙色边的总长度为 %.1f mm', data.fetch(:length) * 25.4)
      end
    end

    def length_input
      curve = path(entities, [p(-2300, -640), p(-1430, 640), p(170, 640)])
      curve + [entities.add_line(p(580, -340), p(2280, -920))]
    end

    def demo_area
      camera(target: [0, 0, 0], height: 4050, plan: true)
      capture('Area', '输入是两个独立的平面', STEP_HOLD_MS) do
        edit('测面积输入') { area_input(:surface) }
      end
      capture('Area', '选中两个面，测量它们的总面积', STEP_HOLD_MS) do
        edit('选中测面积输入') { @model.selection.add(area_input(:input)) }
      end
      capture('Area', nil, STEP_HOLD_MS) do
        surfaces = edit('选中测面积输入') do
          input = area_input(:input)
          @model.selection.add(input)
          input
        end
        data = ops::Area.run(@model, @model.selection.to_a).data
        raise 'Area 未测量全部输入面' unless data.fetch(:faces) == surfaces.size

        edit('已测量的面着色') do
          @model.selection.clear
          surfaces.each { |surface| tint(surface, :result) }
        end
        format('橙色面的总面积为 %.2f 平方米', data.fetch(:area) * 0.0254**2)
      end
    end

    def area_input(role)
      points = [rectangle(-2200, -1100, -450, 900),
                [p(150, -880), p(2180, -880), p(1860, 650), p(650, 1180)]]
      points.map { |outline| tint(face(entities, outline), role) }
    end

    def demo_union
      demo_boolean_combine(:union, '橙色实体合并了两个群组占据的体积')
    end

    def demo_intersection
      demo_boolean_combine(:intersect, '橙色实体是两个群组共同占据的部分')
    end

    def demo_boolean_combine(operation, subtitle)
      camera(target: [0, 0, 950], height: 4400)
      command = ops::Boolean::NAMES.fetch(operation)
      capture(command, '两个蓝色实体群组在空间中相交', STEP_HOLD_MS) do
        edit('布尔输入') { boolean_inputs }
      end
      capture(command, '选中参与运算的两个实体群组', STEP_HOLD_MS) do
        edit('选中布尔输入') { @model.selection.add(boolean_inputs) }
      end
      capture(command, subtitle, STEP_HOLD_MS) do
        inputs = edit('布尔输入') { boolean_inputs }
        volumes = inputs.map(&:volume)
        groups = ops::Boolean.run(@model, operation, inputs, keep_originals: false).data.fetch(:groups)
        solid = groups.first
        raise '布尔运算未生成单个闭合实体' unless groups.size == 1 && solid.manifold?

        volume = solid.volume
        expected = operation == :union ? volumes.max < volume && volume < volumes.sum : 0 < volume && volume < volumes.min
        raise '布尔结果的体积与输入不符' unless expected

        edit('布尔结果着色') do
          tint(solid, :result)
          solid.entities.grep(Sketchup::Face).each { |surface| tint(surface, :result) }
        end
      end
    end

    def boolean_inputs
      [prism(entities, rectangle(-2180, -1120, 720, 730), 1450, :input),
       prism(entities, rectangle(-510, -680, 2180, 1230, 420), 1700, :surface)]
    end

    def demo_cutters
      camera(target: [-200, -580, 1330], height: 4250)
      toggle = '显示/隐藏切割体'
      capture(toggle, '差集保留了切割体副本，默认隐藏「Ben-布尔切割体」标签', STEP_HOLD_MS) do
        retained_window_cutter
      end
      capture(toggle, '显示「Ben-布尔切割体」标签，紫色副本出现在窗洞处', STEP_HOLD_MS) do
        retained_window_cutter(toggles: 1)
      end
      capture(toggle, '再次切换标签，隐藏切割体副本并露出窗洞', STEP_HOLD_MS) do
        retained_window_cutter(toggles: 2)
      end

      select = '选择切割体'
      capture(select, '显示标签，紫色切割体副本尚未选中', STEP_HOLD_MS) do
        retained_window_cutter(toggles: 1)
      end
      capture(select, '高亮显示当前编辑层级中实际选中的切割体副本', STEP_HOLD_MS) do
        copy = retained_window_cutter(toggles: 1)
        picked = ops::Boolean.select_cutters(@model).data.fetch(:cutters)
        unless picked == [copy] && @model.selection.to_a == picked
          raise '选择切割体未选中差集保留的副本'
        end

        edit('高亮所选切割体') { tint(picked.first, :selected) }
      end
    end

    def retained_window_cutter(toggles: 0)
      wall, cutter = edit('墙与窗洞切割体') do
        [prism(entities, rectangle(-2850, -1030, 2450, -660), 2800, :result), window_cutter]
      end
      volume = wall.volume
      data = ops::Boolean.run(@model, :subtract, [wall], cutters: [cutter], keep_cutters: true,
                              hide_retained: true).data
      groups, copies = data.values_at(:groups, :cutters)
      copy = copies.first
      tag = @model.layers[ops::Boolean::CUTTER_TAG]
      unless groups.size == 1 && groups.first.volume < volume && copies.size == 1 && copy.valid? &&
             tag && copy.layer == tag && !tag.visible?
        raise '差集未生成窗洞及其隐藏的切割体副本'
      end

      toggles.times do |index|
        ops::Boolean.toggle_cutters(@model)
        raise '切割体标签未切换到预期状态' unless tag.visible? == index.even?
      end
      copy
    end

    def rotation(degrees)
      Geom::Transformation.rotation(p(0, 0), Geom::Vector3d.new(0, 0, 1), degrees * Math::PI / 180)
    end
  end
end

BenToolboxDemo::Renderer.new.run($tbx_demo_out || '/tmp/tbx_demo_frames', $tbx_demo_only)

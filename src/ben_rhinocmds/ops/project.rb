# frozen_string_literal: true

require_relative 'curve_input'
require_relative 'face_protection'

module BenRhinoCmds
  module Ops
    module Project
      Target = Struct.new(:entities, :faces, :to_world)
      module_function

      def target?(item)
        item.is_a?(Sketchup::Face) || Context.instance?(item)
      end

      def run(model, sources, targets, direction: :axes, output: :group, delete_input: false)
        context = Context.new(model)
        choices = context.selection(targets).select { |item| target?(item) }
        paths = CurveInput.paths(context, sources)
        raise ArgumentError, '请选择投影目标面、群组或组件' if choices.empty?
        raise ArgumentError, '未知投影输出方式' unless [:group, :imprint].include?(output)
        if output == :imprint && choices.grep(Sketchup::Face).any? { |face| !(face.edges & paths.flat_map(&:edges)).empty? }
          raise ArgumentError, '投影源与目标面共用边，请改用独立的源曲线'
        end

        axis = projection_axis(context, model, direction)
        Ops.operation(model, 'Project') do
          sets = targets_in(context.entities, choices, Geom::Transformation.new, output == :imprint)
          raise ArgumentError, '投影目标中没有面' if sets.empty?

          ribbon = make_ribbon(context.entities, paths, sets, axis)
          results = sets.map { |set| [set, intersections(context.entities, ribbon, set)] }
          ribbon.erase!
          raise '投影方向上没有交线' if results.all? { |_set, lines| lines.empty? }

          lost = delete_input ? remove_sources(context.entities, paths) : 0
          group, edges = if output == :imprint
                           [nil, results.flat_map { |set, lines| imprint(set, lines) }]
                         else
                           make_result(context.entities, results.flat_map(&:last))
                         end
          summary = "Project：生成 #{edges.size} 条交线，#{output == :imprint ? '已印到目标' : '已输出到新群组'}，丢失 #{lost} 个源面"
          Result.new(summary: summary, data: { group: group, edges: edges, lost_faces: lost })
        end
      end

      def projection_axis(context, model, direction)
        case direction
        when :axes then CurveInput.axis(context, :zaxis)
        when :view then Context.vec(model.active_view.camera.direction).unit
        when Core::Vec3 then direction.unit
        else raise ArgumentError, '未知投影方向'
        end
      end

      def targets_in(entities, items, to_world, edit)
        faces = items.grep(Sketchup::Face)
        targets = faces.empty? ? [] : [Target.new(entities, faces, to_world)]
        items.select { |item| Context.instance?(item) }.each do |instance|
          if edit
            raise ArgumentError, '目标含锁定的群组或组件' if instance.locked?

            # Editing a definition must not change the other placements.
            instance.make_unique
          end
          children = instance.definition.entities
          targets.concat(targets_in(children, children.to_a, to_world * instance.transformation, edit))
        end
        targets
      end

      def make_ribbon(entities, paths, targets, axis)
        source_points = paths.flat_map(&:points)
        source_min, source_max = source_points.map { |point| point.dot(axis) }.minmax
        target_min = Float::INFINITY
        target_max = -Float::INFINITY
        targets.each do |target|
          target.faces.each do |face|
            face.vertices.each do |vertex|
              value = Context.vec(vertex.position.transform(target.to_world)).dot(axis)
              target_min = value if value < target_min
              target_max = value if value > target_max
            end
          end
        end
        margin = [target_max - target_min, source_max - source_min, 1.0].max * 0.01
        low = axis * (target_min - source_max - margin)
        high = axis * (target_max - source_min + margin)
        group = entities.add_group
        faces = paths.sum do |path|
          path.points.each_cons(2).count do |a, b|
            next false if (b - a).cross(axis).norm <= Core::EPSILON

            points = CurveInput.local_points([a + low, b + low, b + high, a + high], group.transformation.inverse)
            !!group.entities.add_face(points)
          end
        end
        raise '源曲线平行于投影方向，无法生成投影带' if faces.zero?

        group
      end

      def intersections(entities, ribbon, target)
        surface = entities.add_group
        to_surface = surface.transformation.inverse * target.to_world
        mesh = Geom::PolygonMesh.new
        target.faces.each do |face|
          triangles = face.mesh(0)
          triangles.polygons.each do |polygon|
            points = polygon.map { |index| triangles.point_at(index.abs).transform(to_surface) }
            mesh.add_polygon(points)
          end
        end
        unless surface.entities.fill_from_mesh(mesh, true, 0)
          raise '无法复制目标面的投影网格'
        end

        clip = entities.add_group
        from_world = surface.transformation.inverse
        # Both transforms are expressed in the coordinate system of cutting
        # geometry (the target mesh's own Entities).
        edges = ribbon.entities.intersect_with(false, from_world * ribbon.transformation, clip.entities,
                                               from_world * clip.transformation, true,
                                               surface.entities.grep(Sketchup::Face))
        edges.select(&:valid?).map do |edge|
          edge.vertices.map { |vertex| Context.vec(vertex.position.transform(clip.transformation)) }
        end
      ensure
        clip.erase! if clip&.valid?
        surface.erase! if surface&.valid?
      end

      def make_result(entities, lines)
        group = entities.add_group
        group.name = 'Project'
        edges = add_lines(group, lines)
        CurveInput.weld(group.entities, edges)
        [group, edges]
      end

      def add_lines(group, lines)
        inverse = group.transformation.inverse
        edges = lines.map do |line|
          group.entities.add_line(*CurveInput.local_points(line, inverse))
        end
        raise '部分投影交线小于建模精度' if edges.any?(&:nil?)

        edges.uniq.select(&:valid?)
      end

      def imprint(target, lines)
        return [] if lines.empty?

        temporary = target.entities.add_group
        inverse = target.to_world.inverse
        local = lines.map { |line| line.map { |point| Context.vec(Context.point(point).transform(inverse)) } }
        add_lines(temporary, local)
        drawing = temporary.explode
        raise '无法将交线印入目标上下文' unless drawing

        edges = drawing.grep(Sketchup::Edge).select(&:valid?)
        raise '未在目标上下文中找到印入的交线' if edges.empty?

        edges
      end

      def remove_sources(entities, paths)
        edges = paths.flat_map(&:edges).select(&:valid?)
        return 0 if edges.empty?

        guard = FaceProtection.new(entities, edges)
        neighbors = edges.flat_map { |edge| edge.faces.flat_map(&:edges) }.uniq - edges
        entities.erase_entities(edges)
        guard.restore(neighbors).lost
      end
    end
  end
end

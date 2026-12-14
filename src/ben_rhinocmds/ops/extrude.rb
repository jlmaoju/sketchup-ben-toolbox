# frozen_string_literal: true

require_relative 'curve_input'
require 'securerandom'

module BenRhinoCmds
  module Ops
    module Extrusion
      Profile = Struct.new(:loops, :normal, :direction, :closed, :smooth, :appearance)
      Geometry = Core::Geometry
      module_function

      def direction(context, value, normal = nil)
        case value
        when :normal then normal&.unit || raise(ArgumentError, '请选择一个面来确定法线')
        when :axes then CurveInput.axis(context, :zaxis)
        when Core::Vec3 then value.unit
        else raise ArgumentError, '请选择方向或拾取两个点'
        end
      end

      def offsets(profile, distance, both)
        raise ArgumentError, '拉伸距离不能为零' unless distance.finite? && distance.abs > Core::EPSILON

        [profile.direction * (both ? -distance : 0.0), profile.direction * distance]
      end

      def preview(profiles, distance, both)
        profiles.flat_map do |profile|
          low, high = offsets(profile, distance, both)
          profile.loops.flat_map do |loop|
            rings = [low, high].map { |delta| loop.map { |point| point + delta } }
            rings = rings.map { |ring| ring + [ring.first] } if profile.closed
            rings + loop.map { |point| [point + low, point + high] }
          end
        end
      end

      def execute(model, command, context, profiles, distance, both, cap, grouped)
        profiles.each { |profile| validate(profile, distance, both, cap) }
        Ops.operation(model, command) do
          deleted, skipped = yield if block_given?
          groups = []
          loose = []
          solid = 0
          profiles.each do |profile|
            group = context.entities.add_group
            group.name = command
            build(group, profile, distance, both, cap)
            if cap && profile.closed
              raise '封口后未形成实体，已撤销' unless group.manifold?

              solid += 1
            end
            if grouped
              groups << group
            else
              result = group.explode
              raise '无法将拉伸结果输出到当前上下文' unless result

              loose.concat(result)
            end
          end
          size = distance.abs * (both ? 2 : 1)
          summary = "#{command}：生成 #{profiles.size} 处拉伸（#{solid} 个封闭体），总拉伸 #{Units.length(size)}"
          summary += "，已删除 #{deleted} 个输入面" if deleted && deleted.positive?
          summary += '，组件有多个实例，未删除其中的输入面' if skipped
          Result.new(summary: summary, data: { groups: groups, entities: loose, solids: solid, distance: size })
        end
      end

      def validate(profile, distance, both, cap)
        offsets(profile, distance, both)
        return unless profile.closed && cap

        raise ArgumentError, '封口只适用于平面闭合轮廓' unless profile.normal
        if profile.normal.dot(profile.direction).abs <= Core::EPSILON
          raise ArgumentError, '拉伸方向与封口平面平行'
        end
      end

      def build(group, profile, distance, both, cap)
        to_group = group.transformation.inverse
        low, high = offsets(profile, distance, both)
        sweep = high - low
        loops = profile.loops.map.with_index do |loop, index|
          next loop unless profile.closed
          orientation = Geometry.loop_normal(loop).dot(sweep)
          flip = index.zero? ? orientation.negative? : orientation.positive?
          flip ? loop.reverse : loop
        end
        entities = group.entities
        if cap && profile.closed
          normal = profile.normal.dot(sweep).negative? ? profile.normal * -1 : profile.normal
          add_cap(entities, loops, low, normal * -1, to_group, profile.appearance)
          add_cap(entities, loops, high, normal, to_group, profile.appearance)
        end
        verticals = []
        loops.each do |loop|
          outline = profile.closed ? loop + [loop.first] : loop
          outline.each_cons(2) do |a, b|
            normal = (b - a).cross(sweep)
            next if normal.norm <= Core::EPSILON

            quad = [a + low, b + low, b + high, a + high]
            side = add_face(entities, quad, normal, to_group, profile.appearance)
            verticals.concat(side.edges.select do |edge|
              direction = Context.vec(edge.end.position) - Context.vec(edge.start.position)
              world = Context.vec(Geom::Vector3d.new(*direction.to_a).transform(group.transformation))
              world.cross(sweep.unit).norm <= Core::EPSILON
            end) if profile.smooth
          end
        end
        raise '选取的方向未生成侧面' if entities.grep(Sketchup::Face).empty?

        verticals.uniq.each do |edge|
          next unless edge.valid? && edge.faces.size == 2

          edge.soft = true
          edge.smooth = true
        end
      end

      def add_cap(entities, loops, displacement, normal, to_group, style)
        outer, *holes = loops
        face = add_face(entities, outer.map { |point| point + displacement }, normal, to_group, style)
        holes.each do |hole|
          points = CurveInput.local_points(hole.map { |point| point + displacement }, to_group)
          fill = entities.add_face(points)
          raise '无法保留封口中的洞口' unless fill && fill != face && face.valid?

          fill.erase!
        end
        raise '封口未保留预期的洞口' unless face.valid? && face.loops.size == loops.size

        apply_appearance(face, style)
      end

      def add_face(entities, points, normal, to_group, style)
        local = CurveInput.local_points(points, to_group)
        face = entities.add_face(local)
        raise '拉伸产生了无法建面的边界，请检查尺寸或自交' unless face

        # Either perpendicular is valid geometrically. Retain the requested
        # front side even if the receiving group's placement is mirrored.
        front = Geom::Vector3d.new(*normal.to_a).transform(to_group)
        face.reverse! if front.dot(face.normal).negative?
        apply_appearance(face, style)
        face
      end

      def apply_appearance(face, style)
        return unless style

        face.material, face.back_material, face.layer = style
      end
    end

    module ExtrudeCrv
      module_function

      def profiles(context, items, direction: :axes)
        chosen = Extrusion.direction(context, direction)
        CurveInput.paths(context, items).map do |path|
          points = path.closed? ? path.points[0...-1] : path.points
          plane = Core::CurveGeometry.plane(points, chosen)
          normal = plane.normal if points.all? { |point| plane.project(point).z.abs <= Core::EPSILON }
          curve = path.edges.first.curve
          smooth = !!curve && path.edges.all? { |edge| edge.curve == curve }
          Extrusion::Profile.new([points], normal, chosen, path.closed?, smooth, nil)
        end
      end

      def run(model, items, distance:, direction: :axes, two_sides: false, cap: false, grouped: true)
        context = Context.new(model)
        geometry = profiles(context, items, direction: direction)
        Extrusion.execute(model, 'ExtrudeCrv', context, geometry, distance, two_sides, cap, grouped)
      end
    end

    module ExtrudeSrf
      FacePick = Struct.new(:face, :transformation, :path) do
        # The path starts in active_entities and ends with the picked face.
        def self.from_path(path)
          *instances, face = path
          # The first instance is in the active drawing context, where SketchUp
          # exposes its placement in model space. Deeper placements are local.
          world = instances.reduce(Geom::Transformation.new) { |placement, instance| placement * instance.transformation }
          new(face, world, instances)
        end

        def valid_in?(context)
          parent = context.entities.parent
          path.each do |instance|
            return false unless Context.instance?(instance) && instance.valid? && instance.parent == parent

            parent = instance.definition
          end
          !path.empty? && face.is_a?(Sketchup::Face) && face.valid? && face.parent == parent
        end
      end

      module_function

      def profiles(context, items, direction: :normal)
        build_profiles(context, sources(context, items), direction)
      end

      def sources(context, items)
        faces = context.selection(items.grep(Sketchup::Face))
        nested = items.grep(FacePick).select { |pick| pick.valid_in?(context) }.uniq { |pick| [pick.path, pick.face] }
        raise ArgumentError, '请选择面' if faces.empty? && nested.empty?

        faces + nested
      end

      def build_profiles(context, input, direction)
        input.map do |item|
          face = item.is_a?(FacePick) ? item.face : item
          outer = face.outer_loop
          loops = ([outer] + (face.loops - [outer])).map do |loop|
            loop.vertices.map do |vertex|
              position = vertex.position
              position = position.transform(item.transformation) if item.is_a?(FacePick)
              Context.vec(position)
            end
          end
          normal = Context.vec(face.normal).unit
          if item.is_a?(FacePick)
            # Recompute the perpendicular after nonuniform scaling. Orient it
            # toward the transformed front side even when the winding mirrors.
            front = Context.vec(face.normal.transform(item.transformation))
            normal = Core::Geometry.loop_normal(loops.first).unit
            normal *= -1 if normal.dot(front).negative?
          end
          chosen = Extrusion.direction(context, direction, normal)
          Extrusion::Profile.new(loops, normal, chosen, true, false, [face.material, face.back_material, face.layer])
        end
      end

      def run(model, items, distance:, direction: :normal, two_sides: false, cap: true, grouped: true, delete_input: false)
        context = Context.new(model)
        input = sources(context, items)
        geometry = build_profiles(context, input, direction)
        Extrusion.execute(model, 'ExtrudeSrf', context, geometry, distance, two_sides, cap, grouped) do
          erase_input(model, context, input) if delete_input
        end
      end

      def erase_input(model, context, input)
        loose = input.grep(Sketchup::Face)
        nested = input.grep(FacePick)
        kept, removable = nested.partition do |pick|
          owner = pick.path.last
          !owner.is_a?(Sketchup::Group) &&
            (owner.definition.instances.size > 1 || owner.definition.count_used_instances > 1)
        end
        context.entities.erase_entities(loose) unless loose.empty?
        targets = deletion_targets(model, removable)
        targets.each do |path|
          face = path.last
          face.erase!
          raise '无法删除输入面，已撤销' if face.valid?
        end
        targets.sort_by(&:size).reverse_each do |path|
          owner = path[-2]
          owner.erase! if owner.is_a?(Sketchup::Group) && owner.valid? && !contains_faces?(owner.definition.entities)
        end
        [loose.size + targets.size, !kept.empty?]
      end

      def deletion_targets(model, picks)
        paths = picks.map { |pick| pick.path + [pick.face] }
        return paths unless picks.any? { |pick| pick.path.any? { |owner| owner.definition.instances.size > 1 } }

        # make_unique replaces child identities. Mark the selected descendants
        # so their copies can be located without relying on entity order.
        dictionary = "ben_rhinocmds/extrude_#{SecureRandom.uuid}"
        definitions = model.definitions.to_a
        originals = paths.flat_map { |path| path.drop(1) }.uniq
        ids = originals.each_with_index.to_h
        ids.each { |entity, id| entity.set_attribute(dictionary, 'source', id) }
        paths.map do |root, *descendants|
          descendants.each_with_object([root]) do |original, resolved|
            owner = resolved.last
            if owner.definition.instances.size > 1
              owner.make_unique
              raise '无法独立输入所在的群组或组件，已撤销' if owner.definition.instances.size > 1
            end
            entities = owner.definition.entities
            id = ids.fetch(original)
            entity = entities.find { |child| child.get_attribute(dictionary, 'source') == id }
            raise '无法在独立副本中定位输入面，已撤销' unless entity

            resolved << entity
          end
        end
      ensure
        if dictionary
          originals.each { |entity| entity.delete_attribute(dictionary) if entity.valid? }
          (model.definitions.to_a - definitions).each do |definition|
            definition.entities.each do |entity|
              entity.delete_attribute(dictionary) if entity.attribute_dictionary(dictionary)
            end
          end
        end
      end

      def contains_faces?(entities)
        entities.any? do |item|
          item.is_a?(Sketchup::Face) || (Context.instance?(item) && contains_faces?(item.definition.entities))
        end
      end
    end
  end
end

# frozen_string_literal: true

require_relative 'context'
require_relative '../units'

module BenRhinoCmds
  module Ops
    module Length
      module_function

      def run(model, items)
        context = Context.new(model)
        input = context.selection(items)
        selected = Context.edge_roots(input, face_edges: false) + input.select { |item| Context.instance?(item) }
        edges = 0
        curves = {}
        length = 0.0
        Context.each_leaf(selected, Geom::Transformation.new) do |item, placement, path|
          next unless item.is_a?(Sketchup::Edge)

          a, b = item.vertices.map { |vertex| vertex.position.transform(placement) }
          length += a.distance(b).to_f
          edges += 1
          curve = item.curve
          curves[[path, curve]] = true if curve
        end
        raise ArgumentError, '请选择边、曲线或包含边的实例' if edges.zero?

        summary = "Length：总长 #{Units.length(length)}，#{edges} 条边，#{curves.size} 条曲线"
        Result.new(summary: summary, data: { length: length, edges: edges, curves: curves.size })
      end
    end

    module Area
      module_function

      def run(model, items)
        context = Context.new(model)
        count = 0
        area = 0.0
        Context.each_leaf(context.selection(items), Geom::Transformation.new) do |item, placement, _path|
          next unless item.is_a?(Sketchup::Face)

          area += item.area(placement)
          count += 1
        end
        raise ArgumentError, '请选择面或包含面的实例' if count.zero?

        summary = "Area：总面积 #{Units.area(area)}，#{count} 个面"
        Result.new(summary: summary, data: { area: area, faces: count })
      end
    end

    module BoundingBox
      # Corner indices use X/Y/Z as the low/middle/high bit respectively.
      SIDES = [[0, 2, 3, 1], [4, 5, 7, 6], [0, 1, 5, 4],
               [1, 3, 7, 5], [3, 2, 6, 7], [2, 0, 4, 6]].freeze

      module_function

      def run(model, items, frame: :world, output: :solid, individual: false)
        raise ArgumentError, '未知包围盒输出类型' unless [:solid, :wire].include?(output)

        context = Context.new(model)
        selection = context.selection(items)
        selected_edges = selection.grep(Sketchup::Edge).to_h { |edge| [edge, true] }
        whole_curves = {}
        selected = selection.map do |item|
          curve = item.curve if item.is_a?(Sketchup::Edge)
          if curve
            whole_curves.fetch(curve) { whole_curves[curve] = curve.edges.all? { |edge| selected_edges.key?(edge) } } ? curve : item
          else
            item
          end
        end.uniq
        raise ArgumentError, '请选择要创建包围盒的对象' if selected.empty?

        batches = individual ? selected.map { |item| [item] } : [selected]
        frame_to_world = context.frame(frame)
        from_world = frame_to_world.inverse
        bounds = batches.map { |batch| Core::Geometry.bounds(Context.points(batch, from_world)) }.compact
        raise ArgumentError, '所选对象没有可用的几何范围' if bounds.empty?

        Ops.operation(model, 'BoundingBox') do
          groups = []
          sizes = bounds.map do |min, max|
            size = min.zip(max).map { |low, high| high - low }
            group = context.entities.add_group
            group.name = 'BoundingBox'
            frame_to_group = group.transformation.inverse * frame_to_world
            build(group.entities, min, max, size, output, frame_to_group)
            groups << group
            size
          end
          labels = sizes.map { |size| size.map { |length| Units.length(length) }.join(' × ') }
          suffix = bounds.size < batches.size ? "，跳过 #{batches.size - bounds.size} 个没有几何范围的对象" : ''
          summary = "BoundingBox：生成 #{groups.size} 个包围盒，#{labels.join('；')}#{suffix}"
          Result.new(summary: summary, data: { groups: groups, sizes: sizes })
        end
      end

      def build(entities, min, max, size, output, to_local)
        corners = Array.new(8) do |index|
          coordinates = 3.times.map { |axis| index[axis].zero? ? min[axis] : max[axis] }
          Geom::Point3d.new(*coordinates).transform(to_local)
        end
        axes = 3.times.select { |axis| size[axis] > Core::EPSILON }
        bits = axes.map { |axis| 1 << axis }
        case axes.size
        when 0
          entities.add_cpoint(corners[0])
        when 1
          add_edge(entities, corners[0], corners[bits.first])
        when 2
          indices = [0, bits[0], bits[0] | bits[1], bits[1]]
          points = indices.map { |index| corners[index] }
          if output == :solid
            add_face(entities, points)
          else
            (points + [points.first]).each_cons(2) { |a, b| add_edge(entities, a, b) }
          end
        when 3
          if output == :solid
            # Keep normals outward even under a mirrored edit transformation.
            center = Geom::Point3d.new(*min.zip(max).map { |a, b| (a + b) / 2 }).transform(to_local)
            SIDES.each do |ids|
              points = ids.map { |index| corners[index] }
              face = add_face(entities, points)
              face.reverse! if center.vector_to(points.first).dot(face.normal).negative?
            end
          else
            corners.each_index do |index|
              bits.each { |bit| add_edge(entities, corners[index], corners[index | bit]) if (index & bit).zero? }
            end
          end
        end
      end

      def add_face(entities, points)
        entities.add_face(points) || raise('无法创建包围盒面，尺寸可能小于 SketchUp 的建模精度')
      end

      def add_edge(entities, start, stop)
        entities.add_line(start, stop) || raise('无法创建包围盒边，尺寸可能小于 SketchUp 的建模精度')
      end
    end
  end
end

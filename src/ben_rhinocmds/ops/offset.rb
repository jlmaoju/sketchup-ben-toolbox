# frozen_string_literal: true

require_relative 'curve_input'

module BenRhinoCmds
  module Ops
    module Offset
      Output = Struct.new(:points, :closed, :arc, :band, :auto_cap) do
        def band_ends
          return [] unless band

          [[band.points.last, points.last], [points.first, band.points.first]]
        end
      end
      Arc = Struct.new(:center, :radial, :normal, :angle, :segments)
      Geometry = Core::CurveGeometry

      module_function

      def run(model, items, **options)
        context = Context.new(model)
        outputs = plan(context, items, **options)
        generate_face = options.fetch(:generate_face, false)
        Ops.operation(model, 'Offset') do
          entities = context.entities
          existing = entities.grep(Sketchup::Edge).to_h { |edge| [edge, edge_points(edge)] }
          face_count = entities.grep(Sketchup::Face).size
          created = {}
          boundaries = []
          curves = outputs.map do |output|
            curve = add_curve(entities, output)
            record_edges(curve, output.points.size - 1, existing, created)
            if generate_face && output.closed
              boundaries << [curve, output.points[0...-1]]
            elsif output.band
              ends = output.band_ends.map { |pair| entities.add_line(*pair.map { |point| Context.point(point) }) }
              record_edges(ends, 2, existing, created)
              bounds = curve + ends + output.band.edges
              outline = output.band.points + output.points.reverse
              boundaries << [bounds, outline]
            end
            curve
          end

          boundaries.each { |boundary, points| ensure_face(entities, boundary, points) }
          # A native coplanar split may replace faces or change their loops.
          # Edge identity and endpoints must survive, including the band input.
          unless unchanged_edges?(existing) && unchanged_edges?(created) &&
                 entities.grep(Sketchup::Edge).size == existing.size + created.size
            raise '偏移输出会改变已有几何，已撤销'
          end
          curves.zip(outputs).each { |curve, output| validate_curve(curve, output.closed) }
          faces = boundaries.map do |boundary, _points|
            bounded_face(boundary) || raise('闭合轮廓无法生成面，请检查平面与自交')
          end.uniq

          closed = outputs.count(&:closed)
          summary = "Offset：生成 #{outputs.size} 条偏移轮廓，其中 #{closed} 条闭合，生成 #{faces.size} 个面"
          summary += '，开放曲线已自动平封口以生成面' if outputs.any?(&:auto_cap)
          if !generate_face && (split_faces = entities.grep(Sketchup::Face).size - face_count).positive?
            summary += "，已有面自动切分，新增 #{split_faces} 个面"
          end
          Result.new(summary: summary, data: { edges: curves.flatten, faces: faces, closed: closed, outputs: outputs })
        end
      end

      def add_curve(entities, output)
        if output.arc
          arc = output.arc
          CurveInput.arc(entities, arc.center, arc.radial, arc.normal, arc.angle, arc.segments)
        else
          entities.add_curve(output.points.map { |point| Context.point(point) })
        end
      end

      def edge_points(edge)
        edge.vertices.map { |vertex| Context.vec(vertex.position) }
      end

      def record_edges(edges, count, existing, created)
        error = '偏移曲线与现有边重叠，或有边小于建模精度'
        raise error unless edges.size == count

        edges.each do |edge|
          raise error unless edge&.valid? && !existing.key?(edge) && !created.key?(edge)

          a, b = edge_points(edge)
          delta = b - a
          length = delta.norm
          raise error if length <= Core::EPSILON

          axis = delta * (1.0 / length)
          overlap = [existing, created].any? do |snapshot|
            snapshot.any? { |_edge, (c, d)| overlapping?(a, axis, length, c, d) }
          end
          raise error if overlap

          created[edge] = [a, b]
        end
      end

      def overlapping?(a, direction, length, c, d)
        start = c - a
        finish = d - a
        return false unless start.cross(direction).norm <= Core::EPSILON && finish.cross(direction).norm <= Core::EPSILON

        low, high = [start.dot(direction), finish.dot(direction)].minmax
        [high, length].min - [low, 0].max > Core::EPSILON
      end

      def unchanged_edges?(snapshot)
        snapshot.all? do |edge, (a, b)|
          next false unless edge.valid?

          first, last = edge_points(edge)
          (first.near?(a) && last.near?(b)) || (first.near?(b) && last.near?(a))
        end
      end

      def validate_curve(edges, closed)
        topology = Core::Chains.build(edges.to_h { |edge| [edge, edge.vertices] })
        vertices = topology.chains.first.vertices
        unless topology.chains.size == 1 && (vertices.first == vertices.last) == closed &&
               (edges.size == 1 || edges.first.curve && edges.all? { |edge| edge.curve == edges.first.curve })
          raise '偏移未生成预期的焊接轮廓'
        end
      end

      def bounded_face(boundary)
        return unless boundary.all?(&:valid?)

        boundary.first.faces.find do |face|
          outer = face.outer_loop.edges
          outer.size == boundary.size && (outer - boundary).empty?
        end
      end

      def ensure_face(entities, boundary, points)
        raise '偏移输出会改变已有几何，已撤销' unless boundary.all?(&:valid?)
        return if bounded_face(boundary)

        boundary.first.find_faces
        return if bounded_face(boundary)
        raise '偏移输出会改变已有几何，已撤销' unless boundary.all?(&:valid?)

        # In SketchUp 2026 the edge-array overload can abort the operation
        # when it detects an existing face. Verify edge reuse after creation.
        entities.add_face(points.map { |point| Context.point(point) })
      end

      def plan(context, items, distance:, side: :left, corner: :miter, two_sides: false, cap: :none, plane: :auto,
               generate_face: false)
        raise ArgumentError, '偏移距离须大于零' unless distance.finite? && distance > Core::EPSILON
        raise ArgumentError, '未知封口方式' unless [:none, :flat, :round].include?(cap)
        raise ArgumentError, '未知平面选项' unless [:auto, :axes].include?(plane)
        raise ArgumentError, '未知转角方式' unless [:miter, :round, :bevel].include?(corner)

        CurveInput.paths(context, items).flat_map do |path|
          frame = work_plane(context, path, plane)
          points = path.points.map { |point| frame.project(point) }
          if generate_face && (points.map(&:z).minmax.then { |a, b| b - a }) > Core::EPSILON
            raise ArgumentError, '非平面轮廓无法生成面'
          end
          sign = side_sign(side, frame, points)
          amount = distance * sign
          auto_cap = generate_face && two_sides && !path.closed? && cap == :none
          if two_sides && !path.closed? && (cap != :none || auto_cap)
            outline = Core::Polyline.capped_offset_xy(points, amount, cap: auto_cap ? :flat : cap, corner: corner)
            [Output.new(outline.map { |point| frame.lift(point) }, true, nil, nil, auto_cap)]
          else
            offsets = two_sides ? [amount, -amount] : [amount]
            offsets.map do |value|
              output = offset_path(path, frame, points, value, corner)
              output.band = path if generate_face && !path.closed?
              output
            end
          end
        end
      end

      def work_plane(context, path, plane)
        axes = CurveInput.axis_plane(context)
        return axes if plane == :axes

        plane = Geometry.plane(path.points, axes.normal)
        path.points.all? { |point| plane.project(point).z.abs <= Core::EPSILON } ? plane : axes
      end

      def side_sign(side, frame, points)
        return 1 if side == :left
        return -1 if side == :right

        projection = frame.project(side)
        point = Core::Vec3.new(projection.x, projection.y)
        segments = points.each_cons(2).map { |a, b| [Core::Vec3.new(a.x, a.y), Core::Vec3.new(b.x, b.y)] }
        segments.reject! { |a, b| a.near?(b) }
        a, b = segments.min_by { |left, right| (Geometry.closest_on_segment(point, left, right) - point).norm }
        raise ArgumentError, '无法在所选平面上判断偏移方向' unless a

        (b - a).cross(point - a).z.negative? ? -1 : 1
      end

      def offset_path(path, frame, points, amount, corner)
        if path.arc?
          # Fit in the curve's own plane first so a nonzero constant XY height
          # does not preclude a true ArcCurve when using the axes plane.
          arc_frame = Geometry.plane(path.points, frame.normal)
          fit = Geometry.circle(path.points, arc_frame)
          if fit && arc_frame.normal.dot(frame.normal).abs >= 1 - Core::EPSILON
            center, radius, sweep = fit
            sweep *= -1 if arc_frame.normal.dot(frame.normal).negative?
            new_radius = radius - (sweep.positive? ? amount : -amount)
            raise ArgumentError, '内偏移距离达到或超过圆弧半径' if new_radius <= Core::EPSILON

            radial = (path.points.first - center).unit * new_radius
            normal = sweep.negative? ? frame.normal * -1 : frame.normal
            arc = Arc.new(center, radial, normal, sweep.abs, path.edges.size)
            samples = Geometry.arc_points(center, center + radial, normal, arc.angle, arc.segments)
            return Output.new(samples, path.closed?, arc)
          end
        end

        offset = Core::Polyline.offset_xy(points, amount, corner: corner, closed: path.closed?)
        Output.new(offset.map { |point| frame.lift(point) }, path.closed?, nil)
      end
    end
  end
end

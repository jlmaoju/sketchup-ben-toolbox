# frozen_string_literal: true

require_relative 'curve_input'
require_relative '../core/planar_partition'

module BenRhinoCmds
  module Ops
    module TrimFace
      Partition = Core::PlanarPartition
      TOLERANCE = Partition::TOLERANCE
      INVALID_SPLIT = '切割对象没有把这个面分开'
      PROTECTED_GEOMETRY = '裁剪会改变目标面之外的边或面，已撤销'
      OVERLAPPING_EDGES = '裁剪后存在共线重叠的边，已撤销'
      INCOMPLETE_CUTTER = '未能完整保留切割边，已撤销'
      PREVIEW_EDGE_LIMIT = 48
      CONTAINED = [Sketchup::Face::PointInside, Sketchup::Face::PointOnEdge, Sketchup::Face::PointOnVertex,
                   Sketchup::Face::PointOnFace].freeze

      module_function

      # The pick is in model coordinates, like vertices in the active edit context.
      def run(model, face, pick, boundaries)
        context = Context.new(model)
        cutters = context.selection(boundaries)
        unless face.is_a?(Sketchup::Face) && context.selection([face]).any? && !cutters.include?(face)
          raise ArgumentError, '请拾取当前编辑上下文里未被选作切割对象的面'
        end

        outlines, frame = face_plane(face)
        partition, position, removed = cut_regions(outlines, frame, pick, cutters)
        kept = partition.remaining(removed, position)
        original_area = face.area
        kept_area = kept.sum(&:area)
        check_area(kept_area + removed.area, original_area)
        original_vertices = outlines.flatten
        polygons = kept.map do |region|
          vertices = region.loops.flatten
          if vertices.uniq.size != vertices.size
            raise ArgumentError, '保留区域的轮廓在顶点相接，无法安全重建'
          end

          region.loops.map do |loop|
            simplified = simplify(loop, original_vertices)
            simplified.map { |point| frame.lift(point) }
          end
        end

        cutter_edges = Context.edge_roots(cutters, face_edges: false)
        Ops.operation(model, 'Trim') do
          faces = replace_face(context.entities, face, polygons, kept_area, cutter_edges)
          remaining_area = faces.sum(&:area)
          removed_area = original_area - remaining_area
          summary = "Trim：从面上删除 #{Units.area(removed_area)}，保留 #{Units.area(remaining_area)}"
          Result.new(summary: summary, data: { faces: faces, removed_area: removed_area, kept_area: remaining_area })
        end
      end

      def preview(context, face, pick, boundaries)
        fallback = loops(face)
        cutters = context.selection(boundaries)
        edge_count = fallback.sum(&:size) + cutters.sum { |item| item.respond_to?(:edges) ? item.edges.size : 1 }
        return closed_strips(fallback) if edge_count > PREVIEW_EDGE_LIMIT

        outlines, frame = face_plane(face, fallback)
        _, _, removed = cut_regions(outlines, frame, pick, cutters)
        closed_strips(removed.loops.map { |loop| loop.map { |point| frame.lift(point) } })
      rescue ArgumentError
        closed_strips(fallback)
      end

      def closed_strips(loops)
        loops.map { |loop| loop + [loop.first] }
      end

      def loops(face)
        outer = face.outer_loop
        ([outer] + (face.loops - [outer])).map do |loop|
          loop.vertices.map { |vertex| Context.vec(vertex.position) }
        end
      end

      def face_plane(face, outlines = loops(face))
        frame = Core::CurveGeometry.plane(outlines.first, Context.vec(face.normal))
        [outlines.map { |loop| loop.map { |point| xy(frame.project(point)) } }, frame]
      end

      def xy(point)
        Core::Vec3.new(point.x, point.y)
      end

      def cut_regions(outlines, frame, pick, cutters)
        edge_segments = Context.edge_roots(cutters, face_edges: false).each_with_object([]) do |edge, segments|
          points = edge.vertices.map { |vertex| frame.project(Context.vec(vertex.position)) }
          segments << points.map { |point| xy(point) } if points.all? { |point| point.z.abs <= TOLERANCE }
        end
        sections = cutters.grep(Sketchup::Face).flat_map { |face| section(face, frame) }
        partition = Partition.new(outlines, edge_segments + sections)
        raise ArgumentError, INVALID_SPLIT if partition.regions.size < 2

        position = xy(frame.project(pick))
        removed = partition.regions.find { |region| region.location(position) == :inside }
        raise ArgumentError, '请点击要删除的区域内部' unless removed

        [partition, position, removed]
      end

      def section(face, frame)
        rings = loops(face).map { |ring| ring.map { |point| frame.project(point) } }
        spans = rings.flat_map { |ring| ring.each_with_index.map { |v, i| [ring[i - 1], v] } }
        if rings.flatten.all? { |point| point.z.abs <= TOLERANCE }
          return spans.map { |span| span.map { |point| xy(point) } }
        end

        # Crossings with both outer and inner loops delimit the finite
        # intervals belonging to the cutter face.
        hits = rings.flatten.select { |point| point.z.abs <= TOLERANCE }.map { |point| xy(point) }
        spans.each do |a, b|
          next unless (a.z < -TOLERANCE && b.z > TOLERANCE) || (a.z > TOLERANCE && b.z < -TOLERANCE)

          hits << xy(a + (b - a) * (a.z / (a.z - b.z)))
        end
        return [] if hits.empty?

        start = hits.first
        axis = hits.max_by { |point| (point - start).norm } - start
        hits.sort_by { |point| point.dot(axis) }.each_cons(2).select do |a, b|
          next false if a.near?(b, TOLERANCE)

          midpoint = frame.lift((a + b) * 0.5)
          CONTAINED.include?(face.classify_point(Context.point(midpoint)))
        end
      end

      def simplify(loop, original_vertices)
        loop.each_with_index.reject do |point, index|
          before = loop[index - 1]
          after = loop[(index + 1) % loop.size]
          Core::Geometry.straight_through?(before, point, after, TOLERANCE) &&
            original_vertices.none? { |vertex| vertex.near?(point, TOLERANCE) }
        end.map(&:first)
      end

      def replace_face(entities, face, polygons, expected_area, cutter_edges)
        original_edges = face.edges
        curve_members = cutter_edges.map(&:curve).compact.uniq.flat_map(&:edges)
        editable = original_edges.select { |edge| edge.faces == [face] } - cutter_edges - curve_members
        before = entities.grep(Sketchup::Edge)
        sources = (before - editable).to_h { |edge| [edge, EdgeEdits.points(edge)] }
        polygons, contacts = align_boundary(polygons, sources)
        splits = contacts.reject { |_edge, points| points.empty? }
        splittable = cutter_edges.select { |edge| (edge.faces - [face]).empty? }
        raise PROTECTED_GEOMETRY unless (splits.keys - splittable).empty?

        segments = polygons.flatten(1).flat_map { |ring| ring.each_with_index.map { |v, i| [ring[i - 1], v] } }
        obsolete = editable.reject { |edge| segments.any? { |segment| edge_matches?(edge, segment) } }
        ensure_shared_edges!(original_edges - editable - splittable, polygons.flatten(2))
        edges = (before - obsolete - splits.keys).to_h { |edge| [edge, endpoints(edge)] }
        other_faces = (entities.grep(Sketchup::Face) - [face]).to_h { |other| [other, face_signature(other)] }
        normal = Context.vec(face.normal)
        front, back, layer = face.material, face.back_material, face.layer
        curves = (contacts.keys & cutter_edges).map(&:curve).compact.uniq.map(&:edges)
        styles = (cutter_edges + curves.flatten).uniq.to_h { |edge| [edge, EdgeEdits.style(edge)] }

        entities.erase_entities([face] + obsolete)
        EdgeEdits.explode_curves(splits.keys)
        pieces = splits.to_h { |edge, points| [edge, split_cutter(edge, points)] }
        pieces.each_value { |parts| parts.each { |part| edges[part] = endpoints(part) } }
        reused = edges.keys.select { |edge| segments.any? { |segment| edge_matches?(edge, segment) } }

        # All coincident spans now have matching endpoints, so the builder
        # can attach the face to the actual cutter segments.
        faces = []
        entities.build do |builder|
          polygons.each do |polygon|
            outer, *holes = polygon.map { |ring| ring.map { |point| Context.point(point) } }
            faces << builder.add_face(outer, holes: holes)
          end
        end
        unless faces.zip(polygons).all? { |kept, polygon| kept&.valid? && kept.loops.size == polygon.size }
          raise '未能按保留的边界生成面'
        end

        faces.each do |kept|
          kept.reverse! if Context.vec(kept.normal).dot(normal).negative?
          kept.material, kept.back_material, kept.layer = front, back, layer
        end
        boundary = faces.flat_map(&:edges).uniq
        restore_curves(entities, curves, pieces, boundary)
        styles.each do |edge, style|
          pieces.fetch(edge, [edge]).each do |part|
            raise INCOMPLETE_CUTTER unless part.valid?

            EdgeEdits.apply_style(part, style) unless EdgeEdits.style(part) == style
            raise INCOMPLETE_CUTTER unless EdgeEdits.style(part) == style
          end
        end
        check_area(faces.sum(&:area), expected_area)
        verify_geometry!(entities, edges, other_faces, faces, reused)
        faces
      end

      def align_boundary(polygons, sources)
        contacts = Hash.new { |hash, edge| hash[edge] = [] }
        polygons = polygons.map do |polygon|
          polygon.map do |ring|
            ring.each_with_index.flat_map do |b, index|
              a = ring[index - 1]
              length = (b - a).norm
              axis = (b - a).unit
              stops = [0.0, length]
              sources.each do |edge, (p, q)|
                overlap = Core::Geometry.collinear_overlap(a, axis, length, p, q, tolerance: TOLERANCE)
                next unless overlap

                low, high = overlap
                cuts = contacts[edge]
                cuts << a if low < -TOLERANCE
                cuts << b if high > length + TOLERANCE
                stops.concat([low, high].select { |distance| distance > TOLERANCE && distance < length - TOLERANCE })
              end
              distinct(stops).drop(1).map do |distance|
                distance == length ? b : a + axis * distance
              end
            end
          end
        end
        [polygons, contacts]
      end

      def distinct(distances)
        distances.sort.each_with_object([]) do |distance, result|
          result << distance if result.empty? || distance - result.last > TOLERANCE
        end
      end

      def split_cutter(edge, points)
        a, b = EdgeEdits.points(edge)
        axis = (b - a).unit
        stops = distinct([0.0, (b - a).norm] + points.map { |point| (point - a).dot(axis) })
        points = stops.map { |distance| a + axis * distance }
        parts = [edge]
        points[1...-1].each do |point|
          target = parts.find do |part|
            p, q = EdgeEdits.points(part)
            Core::CurveGeometry.closest_on_segment(point, p, q).near?(point, TOLERANCE)
          end
          piece = target&.split(Context.point(point))
          raise INCOMPLETE_CUTTER unless piece&.valid?

          parts << piece
        end
        ordered = points.each_cons(2).map { |span| parts.find { |part| edge_matches?(part, span) } }
        unless ordered.none?(&:nil?) && ordered.uniq.size == parts.size &&
               ordered.each_cons(2).all? { |first, last| (first.vertices & last.vertices).size == 1 }
          raise INCOMPLETE_CUTTER
        end
        ordered
      end

      def restore_curves(entities, curves, pieces, boundary)
        curves.each do |members|
          parts = members.flat_map { |edge| pieces.fetch(edge, [edge]) }
          used, loose = parts.partition { |edge| boundary.include?(edge) }
          next if (members & pieces.keys).empty? && (used.empty? || loose.empty?)

          EdgeEdits.explode_curves(parts)
          CurveInput.weld(entities, used)
          CurveInput.weld(entities, loose)
        end
      end

      def edge_matches?(edge, segment)
        a, b = EdgeEdits.points(edge)
        p, q = segment
        (a.near?(p, TOLERANCE) && b.near?(q, TOLERANCE)) || (a.near?(q, TOLERANCE) && b.near?(p, TOLERANCE))
      end

      def ensure_shared_edges!(shared, vertices)
        # Splitting a shared edge would change the neighboring face's topology.
        shared.each do |edge|
          a, b = edge.vertices.map { |vertex| Context.vec(vertex.position) }
          split = vertices.any? do |point|
            !point.near?(a, TOLERANCE) && !point.near?(b, TOLERANCE) &&
              Core::CurveGeometry.closest_on_segment(point, a, b).near?(point, TOLERANCE)
          end
          raise PROTECTED_GEOMETRY if split
        end
      end

      def endpoints(edge)
        edge.vertices.map { |vertex| vertex.position.to_a.map(&:to_f) }.sort
      end

      def face_signature(face)
        loops = face.loops.map { |ring| ring.edges.map(&:entityID).sort }.sort
        [loops, face.normal.to_a, face.material, face.back_material, face.layer]
      end

      def verify_geometry!(entities, edges, other_faces, faces, reused)
        final_faces = entities.grep(Sketchup::Face)
        final_edges = entities.grep(Sketchup::Edge)
        boundary_edges = faces.flat_map(&:edges).uniq
        unchanged_edges = edges.all? { |edge, points| edge.valid? && endpoints(edge) == points }
        unchanged_faces = other_faces.all? { |face, signature| face.valid? && face_signature(face) == signature }
        unless unchanged_edges && unchanged_faces && (final_faces - faces - other_faces.keys).empty? &&
               (reused - boundary_edges).empty? && (final_edges - edges.keys - boundary_edges).empty?
          raise PROTECTED_GEOMETRY
        end
        spans = final_edges.map { |edge| EdgeEdits.points(edge) }
        raise OVERLAPPING_EDGES if Core::Geometry.first_segment_overlap(spans, tolerance: TOLERANCE)
      end

      def check_area(actual, expected)
        return if expected.positive? && (actual - expected).abs <= [expected * 1e-8, 1e-7].max

        raise '裁剪后的面积与计算结果不一致，已撤销'
      end
    end
  end
end

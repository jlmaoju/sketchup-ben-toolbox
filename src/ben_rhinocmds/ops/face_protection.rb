# frozen_string_literal: true

require_relative 'context'

module BenRhinoCmds
  module Ops
    class FaceProtection
      Record = Struct.new(:face, :outer, :holes, :normal, :front, :back, :layer, :area)
      Report = Struct.new(:lost, :restored, :area_changed, keyword_init: true)
      Geometry = Core::Geometry

      def initialize(entities, edges, destinations = {}, loop_edit: nil)
        @entities = entities
        @records = edges.flat_map(&:faces).uniq.map do |face|
          outer = face.outer_loop
          original = points(outer)
          projected = edited_points(outer, destinations, loop_edit)
          normal = Geometry.loop_normal(projected)
          normal = normal * -1 if Geometry.loop_normal(original).dot(Context.vec(face.normal)).negative?
          holes = (face.loops - [outer]).map { |loop| edited_points(loop, destinations, loop_edit) }
          Record.new(face, Geometry.simplified_loop(projected), holes.map { |loop| Geometry.simplified_loop(loop) },
                     normal, face.material, face.back_material, face.layer, face.area)
        end
      end

      def restore(seed_edges, preserve_area: false)
        candidates = seed_edges.select(&:valid?).flat_map(&:faces) + @records.map(&:face).select(&:valid?)
        matches = match(candidates)
        missing = @records - matches.keys
        matches = rebuild(missing, matches) unless missing.empty?
        changed = 0
        matches.each do |record, face|
          changed += 1 if preserve_area && (face.area - record.area).abs > [record.area * 1e-8, 1e-8].max
          face.reverse! if record.normal.dot(Context.vec(face.normal)).negative?
          face.material = record.front
          face.back_material = record.back
          face.layer = record.layer
        end
        Report.new(lost: @records.size - matches.size,
                   restored: matches.count { |record, face| record.face != face }, area_changed: changed)
      end

      private

      def edited_points(loop, destinations, loop_edit)
        vertices = points(loop, destinations)
        loop_edit ? loop_edit.call(vertices) : vertices
      end

      def points(loop, destinations = {})
        loop.vertices.map { |vertex| Context.vec(destinations.fetch(vertex) { vertex.position }) }
      end

      def same_boundary?(record, face)
        outer = face.outer_loop
        holes = face.loops - [outer]
        return false unless record.holes.size == holes.size
        return false unless Geometry.same_loop?(record.outer, Geometry.simplified_loop(points(outer)))

        surfaces = holes.map { |loop| Geometry.simplified_loop(points(loop)) }
        record.holes.all? do |expected|
          index = surfaces.index { |loop| Geometry.same_loop?(expected, loop) }
          index && surfaces.delete_at(index)
        end
      end

      def match(candidates)
        used = {}
        by_size = candidates.uniq.group_by { |face| Geometry.simplified_loop(points(face.outer_loop)).size }
        @records.each_with_object({}) do |record, result|
          pool = by_size.fetch(record.outer.size, [])
          # Prefer the original entity when it still has the same boundary.
          face = record.face
          unless face.valid? && !used[face] && same_boundary?(record, face)
            face = pool.find { |candidate| !used[candidate] && same_boundary?(record, candidate) }
          end
          next unless face

          used[face] = true
          result[record] = face
        end
      end

      def rebuild(missing, matches)
        repairable = missing.select { |record| record.outer.size >= 3 && record.normal.norm > Core::EPSILON }
        return matches if repairable.empty?

        segments = repairable.flat_map do |record|
          ([record.outer] + record.holes).flat_map do |loop|
            loop.each_with_index.map { |point, index| [point, loop[(index + 1) % loop.size]] }
          end
        end
        edges = @entities.grep(Sketchup::Edge).select do |edge|
          a, b = edge.vertices.map { |vertex| Context.vec(vertex.position) }
          segments.any? { |p, q| on_segment?(a, p, q) && on_segment?(b, p, q) }
        end
        return matches if edges.empty?

        before = @entities.grep(Sketchup::Face)
        edges.each { |edge| edge.find_faces if edge.valid? }
        after = @entities.grep(Sketchup::Face)
        created = after - before
        recovered = match(matches.values.select(&:valid?) + edges.select(&:valid?).flat_map(&:faces) + created)
        extra = created - recovered.values
        @entities.erase_entities(extra) unless extra.empty?
        if before.any? { |face| !face.valid? && !matches.value?(face) && !@records.any? { |record| record.face == face } }
          raise '重建会改变其他面，已撤销'
        end

        recovered.select { |_record, face| face.valid? }
      end

      def on_segment?(point, start, stop)
        chord = stop - start
        length = chord.norm
        return false if length <= Core::EPSILON

        offset = point - start
        position = offset.dot(chord) / length
        position >= -Core::EPSILON && position <= length + Core::EPSILON &&
          offset.cross(chord).norm <= Core::EPSILON * length
      end
    end
  end
end

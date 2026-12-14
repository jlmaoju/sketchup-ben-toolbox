# frozen_string_literal: true

require_relative '../core/geometry'

module BenRhinoCmds
  module Ops
    class Context
      # The active drawing context exposes coordinates in model space. An
      # unopened instance still needs its definition-to-parent transformation.
      attr_reader :entities, :to_world, :to_local

      def initialize(model)
        @model = model
        @entities = model.active_entities
        @to_world = model.edit_transform
        @to_local = @to_world.inverse
      end

      def frame(name)
        case name
        when :world then Geom::Transformation.new
        when :axes then @model.axes.transformation
        else raise ArgumentError, '未知坐标系'
        end
      end

      def frame_to_local(name)
        to_local * frame(name)
      end

      def selection(items)
        items.to_a.select do |item|
          next false unless item.valid?

          member = item.is_a?(Sketchup::Curve) ? item.edges.first : item
          member && member.parent == entities.parent
        end.uniq
      end

      def self.vec(point)
        Core::Vec3.new(point.x, point.y, point.z)
      end

      def self.point(vec)
        Geom::Point3d.new(*vec.to_a)
      end

      def self.instance?(entity)
        entity.is_a?(Sketchup::Group) || entity.is_a?(Sketchup::ComponentInstance)
      end

      def self.edge_roots(items, face_edges:)
        items.flat_map do |item|
          case item
          when Sketchup::Edge then [item]
          when Sketchup::Curve then item.edges
          when Sketchup::Face then face_edges ? item.edges : []
          else []
          end
        end.uniq
      end

      def self.each_leaf(items, transformation, path = [], seen = {}, &block)
        items.each do |item|
          next unless item.valid?
          next if seen[item]

          seen[item] = true
          if instance?(item)
            each_leaf(item.definition.entities, transformation * item.transformation, path + [item], {}, &block)
          elsif item.is_a?(Sketchup::Curve)
            each_leaf(item.edges, transformation, path, seen, &block)
          else
            yield item, transformation, path
          end
        end
      end

      def self.points(items, transformation)
        Enumerator.new do |output|
          each_leaf(items, transformation) do |entity, placement, _path|
            case entity
            when Sketchup::Edge, Sketchup::Face
              entity.vertices.each { |vertex| output << vec(vertex.position.transform(placement)) }
            when Sketchup::ConstructionPoint
              output << vec(entity.position.transform(placement))
            when Sketchup::Drawingelement
              bounds = entity.bounds
              next unless bounds.valid?

              8.times { |index| output << vec(bounds.corner(index).transform(placement)) }
            end
          end
        end
      end
    end

    Result = Struct.new(:summary, :data, keyword_init: true)

    module_function

    def operation(model, command)
      started = model.start_operation("Rhino: #{command}", true)
      raise '无法开启撤销事务' unless started

      result = yield
      raise '无法提交撤销事务' unless model.commit_operation

      result
    rescue StandardError
      model.abort_operation if started
      raise
    end
  end
end

# frozen_string_literal: true

require_relative 'geometry'

module BenRhinoCmds
  module Core
    module Chains
      Chain = Struct.new(:vertices, :edges)
      Result = Struct.new(:chains, :branches)
      NEIGHBORS = [-1, 0, 1].repeated_permutation(3).to_a.freeze

      module_function

      # Each edge has a stable key and two vertex keys. Connectivity is topological.
      def build(ends)
        adjacency = Hash.new { |hash, vertex| hash[vertex] = [] }
        ends.each { |edge, (a, b)| [a, b].each { |vertex| adjacency[vertex] << edge } }
        visited = {}
        chains = []
        adjacency.each do |vertex, incident|
          next if incident.size == 2

          incident.each { |edge| chains << walk(edge, vertex, ends, adjacency, visited) unless visited[edge] }
        end
        ends.each do |edge, (vertex, _)|
          chains << walk(edge, vertex, ends, adjacency, visited) unless visited[edge]
        end
        Result.new(chains, adjacency.keys.select { |vertex| adjacency[vertex].size >= 3 })
      end

      def walk(edge, vertex, ends, adjacency, visited)
        chain = Chain.new([vertex], [])
        until visited[edge]
          visited[edge] = true
          chain.edges << edge
          a, b = ends.fetch(edge)
          vertex = vertex == a ? b : a
          chain.vertices << vertex
          incident = adjacency.fetch(vertex)
          break unless incident.size == 2

          edge = incident.find { |candidate| candidate != edge }
        end
        chain
      end

      # Greedy nearest-first pairing. Endpoints participate in at most one pair.
      def gap_pairs(points, tolerance, minimum: nil, exclusive_limit: false)
        buckets = Hash.new { |hash, key| hash[key] = [] }
        candidates = []
        keys = points.keys
        cell_size = [tolerance, EPSILON].max
        keys.each_with_index do |key, index|
          point = points.fetch(key)
          cell = point.to_a.map { |value| (value / cell_size).floor }
          NEIGHBORS.each do |dx, dy, dz|
            neighbor = [cell[0] + dx, cell[1] + dy, cell[2] + dz]
            buckets.fetch(neighbor, []).each do |other_index|
              other = keys[other_index]
              distance = (point - points.fetch(other)).norm
              next if distance > tolerance || (exclusive_limit && distance == tolerance)
              next if minimum && distance <= minimum
              next if block_given? && !yield(other, key)

              candidates << [distance, other_index, index]
            end
          end
          buckets[cell] << index
        end
        used = {}
        candidates.sort.each_with_object([]) do |(_, i, j), pairs|
          next if used[i] || used[j]

          used[i] = used[j] = true
          pairs << [keys[i], keys[j]]
        end
      end

      # Returns consecutive edge runs and their end vertices, including the loop seam.
      def straight_runs(chain, points, degrees)
        vertices = chain.vertices
        edges = chain.edges
        closed = vertices.first == vertices.last
        count = edges.size
        breaks = (0...count).reject do |index|
          next false if index.zero? && !closed

          vertex = vertices[index]
          previous = index.zero? ? vertices[count - 1] : vertices[index - 1]
          degrees.fetch(vertex) == 2 &&
            Geometry.straight_through?(points.fetch(previous), points.fetch(vertex), points.fetch(vertices[index + 1]))
        end
        return [] if breaks.empty?

        finish = closed ? breaks.first + count : count
        breaks.zip(breaks.drop(1) + [finish]).each_with_object([]) do |(start, stop), runs|
          next if stop - start < 2

          run = (start...stop).map { |i| edges[i % count] }
          endpoint = closed ? vertices[stop % count] : vertices[stop]
          a = points.fetch(vertices[start])
          b = points.fetch(endpoint)
          # Check the entire run against one line, even for densely sampled curves.
          chord = b - a
          next if chord.norm <= EPSILON
          next unless (start + 1...stop).all? do |i|
            offset = points.fetch(vertices[i % count]) - a
            offset.cross(chord).norm <= EPSILON * chord.norm
          end

          runs << [run, vertices[start], endpoint]
        end
      end
    end
  end
end

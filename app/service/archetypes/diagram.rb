module Archetypes
  # Where the enchantment builder draws one enchantment: its forms as boxes
  # around an ellipse, its shifts' routes as curved arrows between them, and
  # each sign that reads only this enchantment's forms as a dashed box around
  # those forms. A route from any form (`*`) starts at a small `any` dot in the
  # middle.
  class Diagram
    WIDTH = 720
    NODE_W = 168
    NODE_H = 68
    ANY_R = 16
    PAD = 24

    Node = ::Struct.new(:name, :x, :y, :w, :h, :index, keyword_init: true) {
      def cx = x + (w / 2.0)
      def cy = y + (h / 2.0)
    }
    Edge = ::Struct.new(:from, :to, :shifts, :path, :label_x, :label_y, keyword_init: true)
    Group = ::Struct.new(:name, :x, :y, :w, :h, keyword_init: true)

    attr_reader :enchantment, :height

    def initialize(spec, enchantment_name)
      @spec = spec
      @enchantment = spec.enchantment(enchantment_name)
      @forms = @enchantment["forms"].pluck("name")
      layout
    end

    def nodes = @nodes.values.reject { |node| node.name == "*" }
    def any_node = @nodes["*"]
    def edges = @edges ||= build_edges
    def groups = @groups ||= build_groups

    # Signs drawn as a box: every part reads a form of this enchantment.
    def group_signs
      @spec.signs.select { |sign|
        sign["parts"].any? && sign["parts"].all? { |part|
          part["instance"].blank? && part["sign"].blank? && part["is"].in?(@forms)
        }
      }
    end

    def routes
      @spec.shifts.flat_map { |shift|
        mine = shift["routes"].select { |route| route["enchantment"] == @enchantment["name"] }
        mine.map { |route| [shift["name"], route] }
      }
    end

    private

    def layout
      order = ordered_forms
      any = routes.any? { |_shift, route| route["from"] == "*" }
      count = order.length
      ry = count <= 2 ? 0 : [60 + (count * 18), 190].min
      rx = (WIDTH / 2) - (NODE_W / 2) - PAD - 8
      top = PAD + (count <= 2 && any ? 70 : 20) + (group_signs.any? ? 14 : 0)
      cx = WIDTH / 2.0
      cy = top + ry + (NODE_H / 2.0)
      @nodes = {}
      order.each_with_index { |name, index|
        x, y = position(count, index, cx, cy, rx, ry)
        @nodes[name] = Node.new(
          name:  name,
          x:     (x - (NODE_W / 2.0)).round,
          y:     (y - (NODE_H / 2.0)).round,
          w:     NODE_W,
          h:     NODE_H,
          index: @forms.index(name),
        )
      }
      if any
        any_y = count <= 2 ? PAD + 14 : cy - ANY_R
        size = ANY_R * 2
        @nodes["*"] = Node.new(name: "*", x: cx - ANY_R, y: any_y, w: size, h: size, index: nil)
      end
      @height = (@nodes.values.map { |node| node.y + node.h }.max || 0) + PAD + 30
    end

    def position(count, index, cx, cy, rx, ry)
      case count
      when 1 then [cx, cy]
      when 2 then [index.zero? ? cx - rx : cx + rx, cy]
      else
        angle = ::Math::PI + (index * 2 * ::Math::PI / count)
        [cx + (rx * ::Math.cos(angle)), cy + (ry * ::Math.sin(angle))]
      end
    end

    # The enchantment's forms in their own order, except that the forms one
    # dashed box holds are kept next to each other.
    def ordered_forms
      members = group_signs.map { |sign| sign["parts"].pluck("is") }
      @forms.each_with_object([]) { |form, order|
        next if order.include?(form)

        group = members.find { |names| names.include?(form) }
        together = group ? @forms & group : [form]
        together.each { |name| order << name unless order.include?(name) }
      }
    end

    def build_edges
      pairs = routes.group_by { |_shift, route| [route["from"], route["to"]] }
      pairs.filter_map { |(from, to), list|
        source = @nodes[from]
        target = @nodes[to]
        next if source.nil? || target.nil?

        shifts = list.map(&:first).uniq
        if from == to
          loop_edge(source, shifts)
        else
          curve_edge(source, target, shifts, bend: pairs.key?([to, from]) ? 34 : 18)
        end
      }
    end

    def loop_edge(node, shifts)
      left = node.cx - 22
      right = node.cx + 22
      top = node.y
      Edge.new(
        from:    node.name,
        to:      node.name,
        shifts:  shifts,
        path:    [
          "M#{left} #{top}",
          "C #{left - 18} #{top - 46},",
          "#{right + 18} #{top - 46},",
          "#{right} #{top - 3}",
        ].join(" "),
        label_x: node.cx,
        label_y: top - 44,
      )
    end

    def curve_edge(source, target, shifts, bend:)
      dx = target.cx - source.cx
      dy = target.cy - source.cy
      length = ::Math.sqrt((dx * dx) + (dy * dy)).nonzero? || 1
      control_x = ((source.cx + target.cx) / 2.0) + (-dy / length * bend)
      control_y = ((source.cy + target.cy) / 2.0) + (dx / length * bend)
      start_x, start_y = edge_point(source, control_x, control_y, 2)
      end_x, end_y = edge_point(target, control_x, control_y, 4)
      Edge.new(
        from:    source.name,
        to:      target.name,
        shifts:  shifts,
        path:    [
          "M#{start_x} #{start_y}",
          "Q #{control_x.round(1)} #{control_y.round(1)},",
          "#{end_x} #{end_y}",
        ].join(" "),
        label_x: ((0.25 * start_x) + (0.5 * control_x) + (0.25 * end_x)).round,
        label_y: ((0.25 * start_y) + (0.5 * control_y) + (0.25 * end_y)).round,
      )
    end

    # Where a line from the node's middle toward (x, y) leaves the node, plus
    # `gap` so the arrowhead stays clear of the border.
    def edge_point(node, x, y, gap)
      vx = x - node.cx
      vy = y - node.cy
      length = ::Math.sqrt((vx * vx) + (vy * vy)).nonzero? || 1
      scale = (
        if node.name == "*"
          ANY_R + gap
        else
          [
            vx.zero? ? ::Float::INFINITY : ((node.w / 2.0) + gap) / vx.abs,
            vy.zero? ? ::Float::INFINITY : ((node.h / 2.0) + gap) / vy.abs,
          ].min * length
        end
      )
      [(node.cx + (vx / length * scale)).round(1), (node.cy + (vy / length * scale)).round(1)]
    end

    def build_groups
      group_signs.each_with_index.map { |sign, index|
        members = sign["parts"].pluck("is").filter_map { |name| @nodes[name] }
        pad = 12 + (index * 8)
        left = members.map(&:x).min - pad
        top = members.map(&:y).min - pad
        Group.new(
          name: sign["name"],
          x:    left,
          y:    top,
          w:    members.map { |node| node.x + node.w }.max + pad - left,
          h:    members.map { |node| node.y + node.h }.max + pad - top,
        )
      }
    end
  end
end

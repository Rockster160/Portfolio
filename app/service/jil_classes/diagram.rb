module JilClasses
  # Where the machine builder draws one machine: its states as boxes around an
  # ellipse, its events' routes as curved arrows between them, and each check
  # that reads only this machine's states as a dashed box around those states.
  # A route from any state (`*`) starts at a small `any` dot in the middle.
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
    Edge = ::Struct.new(:from, :to, :events, :path, :label_x, :label_y, keyword_init: true)
    Group = ::Struct.new(:name, :x, :y, :w, :h, keyword_init: true)

    attr_reader :machine, :height

    def initialize(spec, machine_name)
      @spec = spec
      @machine = spec.machine(machine_name)
      @states = @machine["states"].pluck("name")
      layout
    end

    def nodes = @nodes.values.reject { |node| node.name == "*" }
    def any_node = @nodes["*"]
    def edges = @edges ||= build_edges
    def groups = @groups ||= build_groups

    # Checks drawn as a box: every part reads a state of this machine.
    def group_checks
      @spec.checks.select { |check|
        check["parts"].any? && check["parts"].all? { |part|
          part["instance"].blank? && part["check"].blank? && part["is"].in?(@states)
        }
      }
    end

    def routes
      @spec.events.flat_map { |event|
        event["routes"].select { |route| route["machine"] == @machine["name"] }.map { |route|
          [event["name"], route]
        }
      }
    end

    private

    def layout
      order = ordered_states
      any = routes.any? { |_event, route| route["from"] == "*" }
      count = order.length
      ry = count <= 2 ? 0 : [60 + (count * 18), 190].min
      rx = (WIDTH / 2) - (NODE_W / 2) - PAD - 8
      top = PAD + (count <= 2 && any ? 70 : 20) + (group_checks.any? ? 14 : 0)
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
          index: @states.index(name),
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

    # The machine's states in their own order, except that the states one
    # dashed box holds are kept next to each other.
    def ordered_states
      members = group_checks.map { |check| check["parts"].pluck("is") }
      @states.each_with_object([]) { |state, order|
        next if order.include?(state)

        group = members.find { |names| names.include?(state) }
        together = group ? @states & group : [state]
        together.each { |name| order << name unless order.include?(name) }
      }
    end

    def build_edges
      pairs = routes.group_by { |_event, route| [route["from"], route["to"]] }
      pairs.filter_map { |(from, to), list|
        source = @nodes[from]
        target = @nodes[to]
        next if source.nil? || target.nil?

        events = list.map(&:first).uniq
        if from == to
          loop_edge(source, events)
        else
          curve_edge(source, target, events, bend: pairs.key?([to, from]) ? 34 : 18)
        end
      }
    end

    def loop_edge(node, events)
      left = node.cx - 22
      right = node.cx + 22
      top = node.y
      Edge.new(
        from:    node.name,
        to:      node.name,
        events:  events,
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

    def curve_edge(source, target, events, bend:)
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
        events:  events,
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
      group_checks.each_with_index.map { |check, index|
        members = check["parts"].pluck("is").filter_map { |name| @nodes[name] }
        pad = 12 + (index * 8)
        left = members.map(&:x).min - pad
        top = members.map(&:y).min - pad
        Group.new(
          name: check["name"],
          x:    left,
          y:    top,
          w:    members.map { |node| node.x + node.w }.max + pad - left,
          h:    members.map { |node| node.y + node.h }.max + pad - top,
        )
      }
    end
  end
end

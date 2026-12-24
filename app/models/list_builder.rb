# == Schema Information
#
# Table name: list_builders
#
#  id                 :bigint           not null, primary key
#  icon               :string
#  icon_color         :string
#  icon_png           :binary
#  items              :jsonb            not null
#  name               :text             not null
#  parameterized_name :text             not null
#  created_at         :datetime         not null
#  updated_at         :datetime         not null
#  list_id            :bigint           not null
#  user_id            :bigint           not null
#
class ListBuilder < ApplicationRecord
  include HomeScreenIcon

  self.favicon_dir = "/list_builder_favicon"
  self.favicon_color = "#0059FD"

  belongs_to :user
  belongs_to :list

  validates :name, :parameterized_name, presence: true

  before_validation -> { self.parameterized_name = name.parameterize }

  json_attributes :items

  def to_param
    parameterized_name
  end

  def items=(items_list)
    return super unless items_list.is_a?(String) # rubocop:disable Lint/ReturnInVoidContext

    self.items = items_list.split(/\r?\n\r?/).map { |line|
      stripped = line.strip
      stock = 0
      if (sm = stripped.match(/\((\d+)\)\s*$/))
        stock = sm[1].to_i
        stripped = stripped.sub(/\s*\(\d+\)\s*$/, "")
      end

      parts = stripped.split("|", 3)
      next if parts[0].blank?

      name = parts[0].squish
      # "+12" is how many a + tap adds and "-6" how many a - tap takes, each
      # on its own, in either order.
      moves = {}
      while (pm = name.match(/\s([+-])(\d+)\s*$/))
        moves[pm[1] == "+" ? :up : :down] ||= pm[2].to_i
        name = name.sub(/\s*[+-]\d+\s*$/, "").squish
      end
      low = nil
      if (lm = name.match(/\[(\d+)\]\s*$/))
        low = lm[1].to_i
        name = name.sub(/\s*\[\d+\]\s*$/, "").squish
      end

      {
        name:    name,
        img:     parts[1].to_s.strip,
        display: parts[2].to_s.strip.presence,
        stock:   stock,
        low:     low,
        up:      (moves[:up] if moves[:up].to_i > 1),
        down:    (moves[:down] if moves[:down].to_i > 1),
      }.compact
    }.compact
  end

  def listify_items
    items.map { |item|
      name = item[:name]
      name = "#{name} [#{item[:low]}]" if item.key?(:low)
      name = "#{name} +#{item[:up]}" if item[:up].to_i > 1
      name = "#{name} -#{item[:down]}" if item[:down].to_i > 1
      parts = [name]
      parts << " | #{item[:img]}" if item[:img].present?
      parts << " | #{item[:display]}" if item[:display].present?
      parts << " (#{item[:stock]})" if item[:stock].to_i > 0
      parts.join
    }.join("\n")
  end

  # The builder of theirs with this name, any case.
  def self.named(user, name)
    words = name.to_s.squish
    return nil if words.empty?

    scope = where(user: user)
    scope.find_by(parameterized_name: words.parameterize) || scope.find_by("LOWER(name) = ?", words.downcase)
  end

  def item_named(name)
    words = name.to_s.squish.downcase
    items.find { |item| item[:name].to_s.squish.downcase == words }
  end

  # Moves one item's stock by `by`, never below 0, and tells an open page.
  # Returns the new stock, or nil when the builder has no such item.
  def adjust_stock!(name, by)
    change_stock!(name) { |stock| stock + by.to_i }
  end

  def set_stock!(name, stock)
    change_stock!(name) { |_| stock.to_i }
  end

  def broadcast!
    ActionCable.server.broadcast(
      "builder_#{id}_channel",
      { builder_items: items, timestamp: snapshot_stamp },
    )
  end

  # Milliseconds, taken after the read it describes. Broadcasts are delivered
  # on separate worker threads, so the page orders snapshots by this rather
  # than by arrival and drops one that an older write overtook.
  def snapshot_stamp
    (Time.current.to_f * 1000).round
  end

  private

  # Under the same lock the page's own stock writes take, so a drink logged
  # while the page is saving can't be lost to either write.
  def change_stock!(name)
    self.class.with_advisory_lock("list_builder_items_#{id}") {
      reload
      item = item_named(name)
      next nil if item.nil?

      before = item[:stock].to_i
      item[:stock] = [yield(before), 0].max
      save!
      broadcast!
      record_stock_effect(item[:name], item[:stock] - before)
      item[:stock]
    }
  end

  # The builder isn't Dispellable: putting its whole `items` back would undo
  # every other stock change made since. The move is recorded instead, so an
  # undo moves this one item back by the same amount and leaves the rest.
  def record_stock_effect(name, by)
    return if by.zero? || ::Interaction.current.nil?

    ::Dispel::Descriptors.write(
      ::Interaction.current,
      {
        op:      :stock,
        model:   :ListBuilder,
        id:      id,
        name:    name,
        by:      by,
        summary: "#{name} stock on #{self.name}",
      },
    )
  end
end

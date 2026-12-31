# == Schema Information
#
# Table name: quest_boards
#
#  id         :bigint           not null, primary key
#  data       :jsonb            not null
#  icon       :string
#  icon_color :string
#  icon_png   :binary
#  kind       :string           default("quests"), not null
#  name       :string           not null
#  rev        :integer          default(0), not null
#  created_at :datetime         not null
#  updated_at :datetime         not null
#  user_id    :bigint           not null
#
class QuestBoard < ApplicationRecord
  include HomeScreenIcon

  belongs_to :user

  # A trainer board holds workouts, each a list of exercises done in sets,
  # where a quests board holds circles to tap off. Both live on the phone the
  # same way and are stored and installed the same way.
  enum :kind, { quests: "quests", trainer: "trainer" }, default: :quests, validate: true

  # The board is a phone's localStorage blob — item definitions plus a few
  # weeks of per-day counts. Anything past this is a runaway client, not a
  # board.
  MAX_BYTES = 512.kilobytes

  validates :name, presence: true
  validate :data_fits

  # Installed boards carry tokens signed with this purpose in their manifest
  # links.
  def self.install_purpose
    :quest_install
  end

  # Ticks off a quest done somewhere other than the board, as a tap that
  # finished it would: its count for the game day goes to its target, and its
  # log entry lets a hold on the board walk it back. The quest's complete hooks
  # are recorded as already sent, since the thing they do has happened, with
  # `event` as the one its event hook would have logged - so an undo takes that
  # event back too. Only a quest with a fixed target can be ticked; answers nil
  # when there is no such quest or it's already done this period.
  def mark_done!(quest_name, event: nil, at: Time.current)
    entry = tick!(quest_name, event: event, at: at)
    # An open board saves its whole copy on its next tap, so it has to hear of
    # the tick now or that save writes over it.
    MonitorChannel.broadcast_to(user, { id: :"quest-board-#{id}", entry: entry }) if entry
    entry
  end

  # The board's day at `at`, which starts at its reset hour.
  def game_day(at=Time.current)
    reset_hour = data.dig("settings", "resetHour").to_s
    reset_hour = reset_hour.match?(/\A\d+\z/) && reset_hour.to_i < 24 ? reset_hour.to_i : 4
    user.timezone { (at.in_time_zone - reset_hour.hours).to_date }
  end

  # Saves a change made here rather than on a phone. The phone keeps whichever
  # copy was stamped last, so this one has to be newer than any it holds.
  def save_from_server!
    data["updatedAt"] = [(Time.current.to_f * 1000).round, data["updatedAt"].to_i + 1].max
    self.rev += 1
    save!
  end

  # Tells every open copy of the board there's a newer one to pull.
  def broadcast_saved
    MonitorChannel.broadcast_to(user, { id: :"quest-board-#{id}", updated_at: data["updatedAt"] })
  end

  private

  def tick!(quest_name, event:, at:)
    with_lock {
      item = data["items"].to_a.find { |quest| quest["name"].to_s.casecmp?(quest_name.to_s.squish) }
      target = item&.dig("target", "value").to_i if item&.dig("target", "mode") == "fixed"
      next if target.nil? || target < 1

      period = period_for(item, at)
      counts = (data["counts"] ||= {})
      count = counts.dig(period, item["id"]).to_i
      next if count >= target

      (counts[period] ||= {})[item["id"]] = target
      entry = {
        id:      "e#{SecureRandom.hex(4)}",
        item:    item["id"],
        at:      (at.to_f * 1000).round,
        changes: [{ item: item["id"], period: period, delta: target - count }],
        hooks:   sent_hooks(item, target, event),
      }
      values = event&.data.to_h["values"]
      entry[:answers] = values if values.present?
      (data["log"] ||= []) << entry.deep_stringify_keys
      save_from_server!
      entry
    }
  end

  # The board's own reckoning (quests/rules.js): a weekly quest's period is the
  # Monday its week starts on, and one that never resets has the one period.
  def period_for(item, at)
    day = game_day(at)
    case item["reset"]
    when "never" then "all"
    when "weekly" then "w:#{day.beginning_of_week(:monday).iso8601}"
    else "d:#{day.iso8601}"
    end
  end

  def sent_hooks(item, target, event)
    item["hooks"].to_a.select { |hook| hook["on"] == "complete" }.map { |hook|
      payload = { quest: item["name"], count: target, target: target, times: 1, action: :complete }
      payload[:values] = event.data["values"] if event&.data.to_h["values"].present?
      sent = {
        kind:   hook["kind"],
        name:   hook["name"].to_s,
        notes:  hook["notes"].to_s,
        invoke: hook["invoke"].to_s,
        data:   payload,
        state:  :sent,
      }
      sent[:eventId] = event.id if event && hook["kind"] == "event"
      sent
    }
  end

  def data_fits
    errors.add(:data, "is too large") if data.to_json.bytesize > MAX_BYTES
  end
end

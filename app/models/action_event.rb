# == Schema Information
#
# Table name: action_events
#
#  id            :integer          not null, primary key
#  data          :jsonb
#  name          :text
#  notes         :text
#  streak_length :integer
#  timestamp     :datetime
#  created_at    :datetime         not null
#  updated_at    :datetime         not null
#  user_id       :integer
#

class ActionEvent < ApplicationRecord
  include Dispellable

  # The streak is worked out again by the broadcast after every change.
  dispellable label: ->(event) { "#{event.name} log" }, ignore: [:streak_length]

  belongs_to :user
  # The play outlives its event: it keeps its rolls and scores, and only stops
  # syncing onto an event that is no longer there.
  has_one :game_play, dependent: :nullify

  validates :name, presence: true

  # Stored squished so a stray double space or trailing space can't make one
  # food two different foods to an exact search.
  normalizes :name, :notes, with: ->(text) { text.squish }

  before_save { self.timestamp ||= ::Time.current }
  after_create_commit :feed_pet
  # A print starting or ending is what the phone's Progress widget shows.
  after_commit :redraw_progress_widgets, if: -> {
    name.to_s.to_sym.in?(::Familiar::PrintHistory::OUTCOMES.values)
  }

  # How much of terminal-pet's hunger each logged event fills, by event name.
  # The pet lives on the owner's Mac, so only their events reach it.
  PET_FEEDS = { drink: 10, food: 80 }.freeze

  # `:data` exposes every jsonb key generically — `data:transfer!::true`,
  # `data:amount>100`. The aliases below stay for the shapes a bare key lookup
  # can't express (array containment, multi-source presence).
  search_terms :id, :name, :notes, :timestamp, :data,
    data_source: :search_data_source,
    action:      :search_data_actions_any,
    merchant:    :search_data_merchant

  # Sources are stored as top-level truthy keys on `data` (e.g. `{ phone:
  # true, car: true, lat, lng }`) so a single event can accumulate multiple
  # reporters. Query matches events whose data has any of the given source
  # keys.
  scope :search_data_source, ->(*sources) {
    where("data ?| array[:sources]", sources: Array.wrap(sources).flatten.compact.map(&:to_s))
  }
  # Contains ANY
  scope :search_data_actions_any, ->(*qs) {
    where("data -> 'actions' ?| array[:actions]", actions: Array.wrap(qs).flatten.compact)
  }
  # Contains ALL
  scope :search_data_actions_all, ->(*qs) {
    where("data @> ?", { actions: Array.wrap(qs).flatten.compact }.to_json)
  }
  # Substring match on the `merchant` string stored in `data` (transactions).
  #
  # OR'd ILIKE rather than `ILIKE ANY (array[...])`: the search pipeline strips
  # the parentheses around the array when it extracts this scope's WHERE
  # clause, leaving `ILIKE ANY array[...]` — invalid SQL. `merchant:` raised
  # PG::SyntaxError for every query until this was rewritten. The sibling
  # scopes above are unaffected; their `?|` form has no wrapping parens.
  scope :search_data_merchant, ->(*qs) {
    terms = Array.wrap(qs).flatten.compact_blank.map { |q| "%#{q}%" }
    next none if terms.empty?

    where(terms.map { "data->>'merchant' ILIKE ?" }.join(" OR "), *terms)
  }

  private

  def redraw_progress_widgets
    ::AppPush.reload_widgets_later([user])
  end

  # `feed 10 drink Mtn Dew Zero @1791300000`: the pet says what it was, and its
  # hunger counts from when it was had - `timestamp`, which a backdated log sets -
  # rather than from when the Mac got around to hearing about it.
  def feed_pet
    return unless user&.me?

    kind = name.to_s.downcase.to_sym
    amount = PET_FEEDS[kind]
    return unless amount

    PetWorker.tell(:feed, amount, kind, pet_item_words, "@#{timestamp.to_i}")
  end

  # The notes as the pet's words. The Mac takes 8 words at most and reads a
  # leading `@` as a time, so: five words, no `@`s.
  def pet_item_words
    notes.to_s.split.map { |word| word.delete_prefix("@").first(40) }.compact_blank.first(5)
  end
end

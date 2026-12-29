# == Schema Information
#
# Table name: contacts
#
#  id               :bigint           not null, primary key
#  address          :text
#  birth_day        :integer
#  birth_month      :integer
#  birth_year       :integer
#  data             :jsonb
#  email            :text
#  last_name        :text
#  lat              :float
#  lng              :float
#  maiden_name      :text
#  name             :text
#  nickname         :text
#  notes            :text
#  permit_relay     :boolean          default(TRUE)
#  phone            :text
#  raw              :jsonb
#  created_at       :datetime         not null
#  updated_at       :datetime         not null
#  apple_contact_id :text
#  friend_id        :bigint
#  user_id          :bigint
#
class Contact < ApplicationRecord
  include Taggable

  belongs_to :user
  belongs_to :friend, optional: true, class_name: "User"
  has_many :addresses, dependent: :destroy
  # Before the association, so the guests still point here when their names are kept.
  before_destroy :leave_names_on_guest_lists
  has_many :agenda_guests, dependent: :destroy
  has_many :contact_tags, dependent: :destroy
  has_many :tags, through: :contact_tags

  search_terms :id, :name, :nickname, :phone, :email

  json_serialize :raw, coder: ::BetterJsonSerializer

  validates :apple_contact_id, uniqueness: { allow_nil: true }

  after_save :store_primary_address
  after_commit -> { PersonNames.forget! }
  # Keep the derived Birthdays calendar in sync with this contact's birthday.
  after_commit :sync_birthday_event, on: [:create, :update], if: :birthday_sync_relevant?
  after_commit :remove_birthday_event, on: :destroy

  def self.friends
    joins("LEFT JOIN users AS friends ON friends.id = contacts.friend_id")
  end

  # Whoever goes by exactly this name, first and last together.
  def self.named(full_name)
    where("LOWER(CONCAT_WS(' ', NULLIF(name, ''), NULLIF(last_name, ''))) = ?", full_name.to_s.squish.downcase)
  end

  def full_name
    [name, last_name].compact_blank.join(" ")
  end

  # nickname is a comma-separated list; each token is a valid alias.
  NICKNAME_TOKENS_SQL = "regexp_split_to_array(LOWER(nickname), '\\s*,\\s*')".freeze

  def self.name_find(name)
    name = name.to_s.downcase
    return if name.blank?

    # Exact match (no casing)
    found = find_by("name ILIKE ?", name)
    found ||= find_by("? = ANY(#{NICKNAME_TOKENS_SQL})", name)
    found ||= friends.find_by("friends.username ILIKE ?", name)
    # Exact match without 's and/or house|place
    if found.nil? && name =~ /'?s? ?(house|place)?$/
      trimmed = name.gsub(/'?s? ?(house|place)?$/, "")
      found ||= find_by("name ILIKE ?", trimmed)
      found ||= find_by("? = ANY(#{NICKNAME_TOKENS_SQL})", trimmed)
      found ||= friends.find_by("friends.username ILIKE ?", trimmed)
    end
    # Match without special chars
    if found.nil? && name =~ /[^a-z0-9]/
      stripped = name.gsub(/[^ a-z0-9]/, "")
      found ||= find_by("REGEXP_REPLACE(name, '[^ a-z0-9]', '', 'i') ILIKE ?", stripped)
      found ||= find_by(nickname_token_regexp_sql("[^ a-z0-9]"), stripped)
      found ||= friends.find_by("REGEXP_REPLACE(friends.username, '[^ a-z0-9]', '', 'i') ILIKE ?", stripped)
    end
    # Match with only letters
    if found.nil? && name =~ /[^a-z]/
      stripped = name.gsub(/[^a-z]/, "")
      found ||= find_by("REGEXP_REPLACE(name, '[^a-z]', '', 'i') ILIKE ?", stripped)
      found ||= find_by(nickname_token_regexp_sql("[^a-z]"), stripped)
      found ||= friends.find_by("REGEXP_REPLACE(friends.username, '[^a-z]', '', 'i') ILIKE ?", stripped)
    end
    found
  end

  def self.nickname_token_regexp_sql(strip_pattern)
    "EXISTS (SELECT 1 FROM unnest(#{NICKNAME_TOKENS_SQL}) AS nick " \
      "WHERE REGEXP_REPLACE(nick, '#{strip_pattern}', '', 'g') = ?)"
  end

  def serialize
    {
      id:           id,
      name:         name,
      nickname:     nickname,
      username:     username,
      permit_relay: friend_id.presence && permit_relay,
      phone:        phone,
      email:        email,
      birth_month:  birth_month,
      birth_day:    birth_day,
      birth_year:   birth_year,
      maiden_name:  maiden_name,
      notes:        notes,
      tags:         tags.map(&:name),
      data:         data,
    }
  end

  # Full date, only when we actually know the year. Nil for year-less birthdays.
  def full_birthdate
    return unless birth_year && birth_month && birth_day

    ::Date.new(birth_year, birth_month, birth_day)
  end

  # "Jul 6" or "Jul 6, 1995" when a year is on file; nil when no birthday set.
  def birthday_display
    return unless birth_month && birth_day

    base = "#{::Date::ABBR_MONTHNAMES[birth_month]} #{birth_day}"
    birth_year ? "#{base}, #{birth_year}" : base
  end

  def birthday_sync_relevant?
    return true if saved_changes.keys.intersect?(%w[birth_month birth_day birth_year])

    # A name change only matters when there's already a birthday event to rename.
    saved_changes.keys.intersect?(%w[name last_name]) && birth_month.present? && birth_day.present?
  end

  def sync_birthday_event
    BirthdaySync.sync_contact(self)
  end

  def remove_birthday_event
    BirthdaySync.remove_contact(self)
  end

  def primary_address
    addresses.find_by(primary: true) || addresses.first
  end

  attr_writer :primary_address

  def friend?
    friend_id?
  end

  def username
    friend&.username
  end

  def username=(new_username)
    self.friend_id = User.find_by(username: new_username)&.id
  end

  def resync
    return if raw.blank?

    json = raw.deep_symbolize_keys

    raw[:addresses]&.each do |raw_address|
      addresses.find_or_create_by(street: raw_address) { |addr|
        addr.user = user
        lat, lng = AddressBook.new(user).loc_from_address(raw_address) || []
        addr.lat = lat
        addr.lng = lng
      }
    end

    update(
      name:     json[:name]&.split(" ", 2)&.first, # Should include aliases and allow last names?
      phone:    json[:phones]&.first&.dig(:value)&.gsub(/[^\d]/, "")&.last(10),
      email:    json[:emails]&.first&.dig(:value),
      nickname: json[:nickname],
    )
  end

  def store_primary_address
    return if @primary_address.blank?

    # Basically just used for specs
    addresses.find_or_initialize_by(street: @primary_address[:street]).update(
      primary: true,
      user:    user,
      loc:     @primary_address[:loc],
    )
  end

  private

  # An event keeps who was coming, as a plain name, when their contact goes.
  def leave_names_on_guest_lists
    return if full_name.blank?

    agenda_guests.find_each { |guest| guest.update!(contact: nil, name: full_name.first(100)) }
    agenda_guests.reset
  end
end

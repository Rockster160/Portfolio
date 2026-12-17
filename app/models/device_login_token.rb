# == Schema Information
#
# Table name: device_login_tokens
#
#  id         :bigint           not null, primary key
#  attempts   :integer          default(0), not null
#  code       :string           not null
#  expires_at :datetime         not null
#  token      :string           not null
#  used_at    :datetime
#  created_at :datetime         not null
#  updated_at :datetime         not null
#  user_id    :bigint           not null
#
class DeviceLoginToken < ApplicationRecord
  TTL          = 5.minutes
  CODE_LENGTH  = 6
  MAX_ATTEMPTS = 5

  belongs_to :user

  # The `token` and `code` columns hold keyed digests, never the values
  # themselves, so reading the table (a read-only database role, a backup)
  # can't sign anyone in. The plain values exist only on the record `issue!`
  # returns, long enough to be shown or handed over once.
  attr_reader :plain_token, :plain_code

  before_validation :assign_token, :assign_code, :assign_expiry, on: :create
  validates :token, presence: true, uniqueness: true
  validates :code, presence: true

  scope :live, -> {
    where(used_at: nil).where(attempts: ...MAX_ATTEMPTS).where(expires_at: Time.current..)
  }

  # One live credential per user at a time. Issuing a new one retires the
  # previous, so a code left up on some other screen stops working the moment
  # its owner asks for a replacement.
  def self.issue!(user)
    where(user: user).delete_all
    create!(user: user)
  end

  # A credential for someone other than whoever is asking, such as a wall tablet
  # that runs as another person in the house. Nothing on the site calls this:
  # it's reached only from a console on the server (`bin/tablet setup` runs it
  # over ssh), so making one needs access to the server itself.
  def self.issue_for!(who=nil)
    issue!(person!(who))
  end

  # Nothing means the owner, digits are a user id, and anything else is a
  # username or a name the owner has for someone in their contacts (name or
  # nickname), since few people in the house know their own username.
  def self.person!(who)
    who = who.to_s.strip
    return User.me if who.blank?
    return User.find(who) if who.match?(/\A\d+\z/)

    found = User.by_username(who).first
    found ||= User.me.contacts.where.not(friend_id: nil).name_find(who)&.friend
    found || raise(ActiveRecord::RecordNotFound, "No user goes by #{who}")
  end
  private_class_method :person!

  # The QR link. Redeeming it is what signs the scanning device in.
  def self.claim_token(token)
    return if token.blank?

    record = live.find_by(token: digest(token))
    record.user if record&.consume!
  end

  # The numeric code, typed into the password field on the other device. A
  # wrong guess spends part of the token's attempt budget instead of leaving
  # a million tries open for the length of the window.
  def self.claim_code(user, code)
    digits = code.to_s.gsub(/\D/, "")
    return if digits.length != CODE_LENGTH

    record = live.find_by(user: user)
    return if record.nil?

    # Every guess, right or wrong, takes one of the attempts before it is
    # checked, in a single UPDATE that only succeeds while some are left, so a
    # burst of parallel guesses can't all get in under the limit.
    taken = where(id: record.id, attempts: ...MAX_ATTEMPTS).update_all("attempts = attempts + 1") # rubocop:disable Rails/SkipsModelValidations
    return if taken.zero?
    return unless ActiveSupport::SecurityUtils.secure_compare(record.code, digest(digits))

    record.user if record.consume!
  end

  def self.digest(value)
    OpenSSL::HMAC.hexdigest("SHA256", Rails.application.secret_key_base, value.to_s)
  end

  def used?    = used_at.present?
  def expired? = expires_at <= Time.current
  def burned?  = attempts >= MAX_ATTEMPTS
  def live?    = !used? && !expired? && !burned?

  def status
    return :used if used?
    return :expired if expired? || burned?

    :live
  end

  def seconds_remaining = [(expires_at - Time.current).ceil, 0].max
  def formatted_code    = plain_code.to_s.scan(/\d{3}/).join(" ")

  # True only for the one request that marks it used: the UPDATE is
  # conditional on it still being unused, so two requests racing with the same
  # token can't both sign in.
  def consume! # rubocop:disable Naming/PredicateMethod
    now = Time.current
    marked = self.class.where(id: id, used_at: nil).update_all(used_at: now, updated_at: now) # rubocop:disable Rails/SkipsModelValidations
    self.used_at = now if marked == 1
    marked == 1
  end

  private

  def assign_token
    @plain_token = SecureRandom.urlsafe_base64(24)
    self.token = self.class.digest(plain_token)
  end

  def assign_code
    @plain_code = format("%0#{CODE_LENGTH}d", SecureRandom.random_number(10**CODE_LENGTH))
    self.code = self.class.digest(plain_code)
  end

  def assign_expiry
    self.expires_at ||= TTL.from_now
  end
end

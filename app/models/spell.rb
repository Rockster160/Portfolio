# == Schema Information
#
# Table name: spells
#
#  id               :bigint           not null, primary key
#  archived_at      :datetime
#  attunement       :text
#  cast_note        :text
#  code             :text
#  description      :text
#  enabled          :boolean          default(TRUE)
#  familiar_enabled :boolean          default(FALSE), not null
#  last_cast_at     :datetime
#  last_status      :integer
#  name             :text
#  next_cast_at     :datetime
#  prophecy         :text
#  short_key        :text
#  sort_order       :integer
#  tree_order       :integer
#  uuid             :uuid
#  created_at       :datetime         not null
#  updated_at       :datetime         not null
#  tome_id          :bigint
#  user_id          :bigint
#
class Spell < ApplicationRecord
  include ::Orderable

  belongs_to :user, optional: false
  belongs_to :tome, optional: true

  # Only on change: a legacy row with an unreadable prophecy must still be able to
  # save its `last_cast_at` after a run, or VowRunnerWorker would keep
  # finding it pending and re-run it in a loop.
  validate :prophecy_must_be_readable, if: -> { prophecy.present? && prophecy_changed? }

  # Letters only, so a key never reads as a numeric id, and no I or O to
  # mistake for 1 or 0 when it's typed off a label.
  SHORT_KEY_CHARS = [*"A".."Z"] - ["I", "O"]

  before_save :set_next_prophecy
  after_create { reload } # Needed to retrieve the generated uuid on the current instance in memory
  orderable sort_order: :desc, scope: ->(spell) { spell.user.spells }
  scope :ordered, -> { order(tree_order: :desc) } # Override Orderable: tree-aware global ordering
  before_save -> { self.tree_order ||= (user&.spells&.maximum(:tree_order) || 0) + 1 }
  before_create :set_short_key

  has_many :cast_logs
  has_many :shared_spells, dependent: :destroy
  has_many :shared_users, through: :shared_spells, source: :user

  enum :last_status, ::CastLog.statuses

  scope :active, -> { where(archived_at: nil) }
  scope :archived, -> { where.not(archived_at: nil) }
  scope :enabled, -> { where(enabled: true) }
  scope :pending, -> { where(next_cast_at: ..Time.current) }
  scope :sigils, -> {
    where("attunement ~* '(^|\\s)sigil\\('")
  }
  # Attunement is a single bare scope token - no `:` data filters, no regex,
  # not a sigil signature. These are the only spells that can be invoked
  # by name alone (`Arcana.invoke(user, scope, {})`) without constructing a
  # payload, which is what the familiar's invoke_spell talent does.
  scope :plain_scopes, -> {
    where("attunement ~ ?", '^[a-zA-Z][a-zA-Z0-9_-]*$')
  }
  # Owner opted this spell in to assistant invocation. Independent of
  # shared_spells - that governs which humans can see/run it, this governs
  # whether the familiar may cast it for whoever it IS visible to.
  scope :familiar_visible, -> {
    enabled.active.familiar_enabled.where("name IS NOT NULL AND name != ''")
  }
  scope :familiar_enabled, -> { where(familiar_enabled: true) }
  scope :by_method_name, ->(name) {
    where("REPLACE(REGEXP_REPLACE(name, '\\W+', '', 'g'), ' ', '_') = ?", name)
  }
  scope :by_snake_name, ->(name) {
    where("LOWER(REPLACE(REGEXP_REPLACE(name, '\\W+', '', 'g'), ' ', '_')) = ?", name)
  }
  scope :by_attunement, ->(attunement) {
    safe_attunement = Regexp.escape(attunement)
    where("attunement ~* '(^|\\s)#{safe_attunement}(~|:|$)'")
  }
  scope :by_code, ->(code) {
    ilike(code: "%#{code}%")
  }

  # Walk the tome tree in display order and assign sequential tree_order values.
  # Higher tree_order = displayed first (DESC). 2 SELECTs + 1 UPDATE.
  def self.recompute_tree_order(user)
    all_tomes = user.tomes.to_a
    all_spells = user.spells.active.to_a
    tomes_by_parent = all_tomes.group_by(&:parent_id)
    spells_by_tome = all_spells.group_by(&:tome_id)

    ordered_spell_ids = []
    walk = ->(parent_id) {
      child_tomes = (tomes_by_parent[parent_id] || [])
      child_spells = (spells_by_tome[parent_id] || [])
      items = (
        child_tomes.map { |f| [:tome, f] } +
        child_spells.map { |t| [:spell, t] }
      ).sort_by { |_type, item| -(item.sort_order || 0) }

      items.each do |type, item|
        if type == :tome
          walk.call(item.id)
        else
          ordered_spell_ids << item.id
        end
      end
    }

    walk.call(nil)
    return if ordered_spell_ids.empty?

    total = ordered_spell_ids.size
    cases = ordered_spell_ids.each_with_index.map { |id, idx|
      "WHEN #{id.to_i} THEN #{total - idx}"
    }.join(" ")
    user.spells.active.update_all("tree_order = CASE id #{cases} ELSE 0 END")
  end

  def self.links
    ids.each { |id| puts "https://ardesian.com/arcana/spells/#{id}" }
    nil
  end

  def self.s3_export(bucket: FileStorage::DEFAULT_BUCKET)
    data = {
      tomes:         Tome.all.map(&:attributes),
      spells:        all.map(&:attributes),
      shared_spells: SharedSpell.all.map(&:attributes),
    }
    key = "spells/export-#{Time.current.strftime("%Y%m%d-%H%M%S")}.json"
    ::FileStorage.upload(data.to_json, filename: key, bucket: bucket)
    key
  end

  def self.s3_import(key, bucket: FileStorage::DEFAULT_BUCKET)
    if Rails.env.production? && ENV["SKIP_PROD"] != "true"
      raise "DANGEROUS! DO NOT EXECUTE IN PROD! Pass `SKIP_PROD=true` to bypass"
    end

    json = ::FileStorage.mode(:s3) { ::FileStorage.download(key, bucket: bucket) }
    data = JSON.parse(json)

    # Support legacy exports that are just an array of spells
    if data.is_a?(Array)
      return data.map { |attrs|
        spell = find_or_initialize_by(uuid: attrs["uuid"])
        spell.assign_attributes(attrs.except("uuid"))
        spell.save!
        spell
      }
    end

    # Wipe existing data in FK-safe order
    SharedSpell.delete_all
    Spell.delete_all
    Tome.delete_all

    # Import tomes topologically -  parents before children at any depth
    tomes = (data["tomes"] || []).index_by { |f| f["id"] }
    imported = Set.new
    import_tome = ->(attrs) {
      return if imported.include?(attrs["id"])

      import_tome.call(tomes[attrs["parent_id"]]) if attrs["parent_id"] && tomes[attrs["parent_id"]]
      tome = Tome.find_or_initialize_by(id: attrs["id"])
      tome.assign_attributes(attrs)
      tome.save!
      imported << attrs["id"]
    }
    tomes.each_value { |attrs| import_tome.call(attrs) }

    # Import spells
    spells = (data["spells"] || []).map { |attrs|
      spell = find_or_initialize_by(uuid: attrs["uuid"])
      spell.assign_attributes(attrs.except("uuid"))
      spell.save!
      spell
    }

    # Import shared_spells
    (data["shared_spells"] || []).each { |attrs|
      st = SharedSpell.find_or_initialize_by(id: attrs["id"])
      st.assign_attributes(attrs)
      st.save!
    }

    spells
  end

  def self.last_cast_log
    ::CastLog.finished.order(:finished_at).last
  end

  def self.last_error
    ::CastLog.finished.failed.order(:finished_at).last&.ctx&.then { |ctx|
      ctx = ctx.deep_symbolize_keys
      {
        timestamp: Time.zone.parse(ctx[:time_complete]),
        error:     ctx[:error],
        line:      ctx[:error_line],
      }
    }
  end

  # TODO: When renaming a sigil, should call the refactor to go through and edit all of the spells below to change the call

  # refactor_function("ActionEvent.update") { |line| line.methodname = "change" }
  def self.refactor_function(function_call, &refactor)
    by_code(function_call).find_each do |spell|
      puts "\e[94m===== [#{spell.id}] #{spell.name} =====\e[0m" if Rails.env.development?
      parser = ::Arcana::Parser.breakdown(spell.code) { |line|
        next line unless "#{line.varname} = #{line.objname}.#{line.methodname}(...)::#{line.into}".include?(function_call)

        puts "\e[33m#{line}\e[0m" if Rails.env.development?
        refactor.call(line)
        puts "\e[36m#{line}\e[0m" if Rails.env.development?

        line
      }
      spell.update(code: parser.map(&:to_s).join("\n"))
    end
  end

  def self.sigil_regex
    /^\s*sigil(?:\((?<args>.*)\))(?:::(?<into>[A-Z][_0-9A-Za-z|]*))?\s*$/i
  end

  # `[Spellbook]` is per-user — it's built from this person's own sigil
  # spells. `keep:` passes classes straight through Arcana::Schema's access gates;
  # see the note there for why the spell on screen gets to name them.
  def self.schema(user=nil, keep: [], source: nil)
    spells = user.present? ? user.spells.active.enabled.sigils : none
    funcs = "[Spellbook]\n" + spells.filter_map { |spell|
      match = spell.attunement.match(sigil_regex)
      next if match.blank?

      [
        "  #",
        spell.name.gsub(/\W+/, "").gsub(" ", "_"),
        "(",
        match[:args],
        ")::#{match[:into] || :Any}",
      ].join
    }.join("\n")

    classes = ::Enchantments::Schema.for(user)
    (funcs + "\n" + ::Arcana::Schema.for(user, keep: keep, source: source) + classes).html_safe
  end

  # Classes this spell's code actually calls — the `Tesla` in
  # `nav = Tesla.navigate(stop)::Boolean`. Instance calls (`stop.length()`) name
  # a variable rather than a class and are correctly skipped by the capital.
  def used_classes
    code.to_s.scan(/^\s*\*?\w+\s*=\s*([A-Z]\w*)\./).flatten.uniq
  end

  def attunement_type
    attunement.to_s.split(":", 2).first.presence&.to_sym
  end

  # The id or the short key: links printed before short keys existed carry
  # the id.
  def self.from_key(key)
    key = key.to_s.strip
    return find(key) if key.match?(/\A\d+\z/)

    find_by!(short_key: key.upcase)
  end

  # The invoke page, with the cast button
  def short_url
    "rdjn.me/s/#{short_key}"
  end

  # The touchstone: casts the spell as soon as it is opened
  def touchstone_url
    "rdjn.me/r/#{short_key}"
  end

  def needs_inputs?
    sigil? && sigil_args_str.present?
  end

  def sigil?
    attunement.to_s.match?(self.class.sigil_regex)
  end

  # Raw args string from a `sigil(...)` attunement, e.g.
  # `name:String action:["flash" "pulse"]`. Returns nil if not a sigil
  # or the sigil has no args.
  def sigil_args_str
    match = attunement.to_s.match(self.class.sigil_regex)
    return nil if match.blank?

    match[:args].to_s.strip.presence
  end

  # The `params` array to send alongside named args, built from THIS spell's
  # declared arg order rather than the order the caller wrote its keys in. See
  # Arcana::SigilSignature for why the caller's order can't be trusted.
  def sigil_params(named_args)
    ::Arcana::SigilSignature.params(sigil_args_str, named_args)
  end

  def monitor
    return unless attunement.to_s.starts_with?("monitor:")

    attunement.to_s.gsub(/^monitor::?/i, "")
  end

  def monitor?
    attunement_type == :monitor
  end

  def average_duration(count)
    cast_logs.finished.order(:started_at).limit(count).map(&:duration).then { |a| a.sum.to_f / a.length }
  end

  # Ordered by started_at, not finished_at: only started_at is indexed
  # (spell_id, started_at DESC), and ordering on finished_at forced a sort of
  # every cast log the spell has ever logged — ~6s once a spell passed a
  # million rows. For a serialized spell the two orderings agree; when runs do
  # overlap, started_at is the better answer anyway, since the caller wants
  # the run it just kicked off, not whichever one happened to finish last.
  def last_cast_log
    @last_cast_log ||= cast_logs.finished.order(:started_at).last
  end

  def last_error
    last_cast_log&.error
  end

  def last_message
    last_result&.then { |r| r.is_a?(::String) ? r : nil }
  end

  def last_result
    last_cast_log&.result
  end

  def last_output
    last_cast_log&.output
  end

  def last_completion_time
    last_cast_log&.last_completion_time
  end

  def counterspelled?
    !!last_cast_log&.counterspelled?
  end

  def serialize(opts={})
    super(opts.reverse_merge(except: [:created_at, :updated_at, :code, :prophecy, :sort_order, :tree_order, :archived_at]))
  end

  def serialize_with_cast_log
    with_arcana_attrs(last_cast_log&.serialize || {})
  end

  def attunement_match?(scope, &block)
    return false unless scope.to_s.downcase == attunement.to_s.downcase.split(":").first

    Tokenizer.split(attunement).all? { |sub_attunement|
      block.call(sub_attunement)
    }
  end

  # Matching lives in Arcana::AttunementMatch so a lookout written in the same
  # syntax is matched by the same code — see that file for why.
  def match_run(scope, invoke_data, force: false, auth: :invoke, auth_id: nil)
    did_match, first_match = ::Arcana::AttunementMatch.match_with_captures(attunement, scope, invoke_data)
    return if !did_match && !force

    ::Notify.log("[#{id}]\e[35m#{attunement}") unless PrettyLoggerSlices.quiet?

    # pretty_log(scope, invoke_data) if Rails.env.development?
    execute(
      invoke_data.merge(first_match&.match_data || { match_list: [], named_captures: {} }),
      auth: auth, auth_id: auth_id, invoked_scope: scope.to_s,
    )
  end

  # Adopt the casting's own cast log as `last_cast_log` rather than
  # clearing the memo. The invoke loop calls `counterspelled?` on every
  # spell it runs, and re-querying for the row we just wrote costs a lookup
  # per invocation for an object already in memory.
  def execute(data={}, broadcast_spell: nil, auth: :invoke, auth_id: nil, invoked_scope: nil)
    ::Arcana.cast(
      user, code, data,
      spell: self, broadcast_spell: broadcast_spell || self,
      auth: auth, auth_id: auth_id, invoked_scope: invoked_scope
    ).tap { |casting| @last_cast_log = casting.cast_log }
  end

  def accessible_by?(user)
    return false unless user

    user_id == user.id || shared_users.exists?(user.id)
  end

  # Which of the familiar's indexes this spell lands in, if any. `:unsupported` means there
  # is no attunement at all (prophecy-only, or nothing wired) - there is no scope to
  # fire and no signature to call, so `familiar_enabled` would do nothing. The
  # config modal warns on that.
  #
  # Everything with an attunement is an `:invoke`: the familiar invokes the scope and
  # supplies matching data, exactly like `invoke <scope>:<key>:<value>`. That
  # covers filtered attunements (`event:add name::X`) as well as bare scopes.
  def familiar_kind
    return :unsupported if attunement.blank?
    return :sigil if sigil?

    :invoke
  end

  # Leading token of the attunement - the scope `Arcana.invoke` matches on.
  # `event:add name::Transaction` -> "event"; `monitor::deploy` -> "monitor".
  def invoked_scope
    return nil unless familiar_kind == :invoke

    attunement.to_s.strip.split(":").first.presence
  end

  def archived?
    archived_at.present?
  end

  def archive!
    update!(archived_at: Time.current, tome_id: nil)
    Spell.recompute_tree_order(user)
  end

  def unarchive!
    update!(archived_at: nil)
    Spell.recompute_tree_order(user)
  end

  # Readable, but naming an anchor that doesn't exist yet. Not an error: the
  # spell may deliberately be a placeholder written before its feeder. Surfaced
  # on save so it isn't a surprise, and it clears itself once the anchor exists.
  def prophecy_warnings
    ::CronParse.warnings(prophecy, user)
  end

  def broadcast_users
    shared_ids = SharedSpell.where(spell_id: id).pluck(:user_id)
    User.where(id: [user_id] + shared_ids)
  end

  private

  def set_short_key
    self.short_key ||= loop {
      candidate = Array.new(4) { SHORT_KEY_CHARS.sample }.join
      break candidate unless ::Spell.exists?(short_key: candidate)
    }
  end

  def prophecy_must_be_readable
    complaint = ::CronParse.complaint(prophecy)
    errors.add(:prophecy, complaint) if complaint
  end

  def set_next_prophecy
    prior_cast_at = next_cast_at
    self.next_cast_at = prophecy.present? ? ::CronParse.next(prophecy, user) : nil
    if prior_cast_at != next_cast_at
      ::Arcana.invoke(user, :spell, with_arcana_attrs(changed: { next_cast_at: next_cast_at }))
    end
  end
end

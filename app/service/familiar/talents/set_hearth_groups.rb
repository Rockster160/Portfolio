Familiar::Talents.register(
  name:        :set_hearth_groups,
  summary:     "Change which groups THIS hearth watches (its whole list). Hearth chat only. One " \
               "chore always here is pin_chore.",
  description: <<~TXT,
    Set the groups the hearth this chat belongs to watches. A chore, ritual
    or credit button shows on the hearth when it's tagged with ANY of them.
    Pass the FULL list the hearth should watch afterwards, comma-separated -
    to add one, include the ones it already watches (they're listed under
    "This hearth"). "All" shows every chore in the house.
  TXT
  feature:     :chores,
  hearth:      true,
  ritual_step: false,
  args:        {
    groups: { type: :string, required: true, description: "Comma-separated FULL list of groups to watch" },
  },
  confirm:     ->(payload, ctx) {
    hearth = Familiar::HearthAdmin.hearth!(ctx)
    groups = GroupTaggable.normalize(payload[:groups])
    raise "say at least one group - a hearth with none shows nothing" if groups.empty?

    current = hearth.chore_tags
    if groups.map(&:downcase).sort == current.map(&:downcase).sort
      raise "#{hearth.display_name} already watches #{current.join(", ")}"
    end

    { summary: "Show #{groups.join(", ")} on #{hearth.display_name}?", resolved: { tags: groups, hearth_name: hearth.display_name } }
  },
  label:       ->(payload, _ctx) {
    { title: payload[:hearth_name].to_s, sub: "watches #{Array(payload[:tags]).join(", ")}" }
  },
  level:       2,
  execute:     ->(payload, ctx) {
    hearth = Familiar::HearthAdmin.hearth!(ctx)
    revert = Familiar::HearthAdmin.revert_for(hearth, %w[chore_tags chore_tag], summary: "put the groups back")
    hearth.chore_tags = payload[:tags]
    hearth.save!
    hearth.broadcast_changed!
    { conversation_id: hearth.id, tags: hearth.chore_tags, revert: revert }
  },
  receipt:     ->(result, _ctx) {
    "Hearth now watches #{Array(result[:tags]).join(", ")} ✓"
  },
)

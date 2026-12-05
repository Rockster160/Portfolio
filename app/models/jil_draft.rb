# A change to one of someone's Jil tasks, drafted by a stronger model than the
# one Buddy talks on, and applied only once they approve it (JilDrafts).
#
# The session that drafted it is kept on the Mini under `session_id`, so a
# reply to its card carries on with everything that session already worked
# out. One session can propose changes to several tasks, each its own draft
# under the same `session_id`. It's forgotten at `close_at`, a day after the
# last of them was settled.
# == Schema Information
#
# Table name: jil_drafts
#
#  id                   :bigint           not null, primary key
#  action               :integer
#  before               :jsonb            not null
#  branch_schema        :text
#  close_at             :datetime
#  closed_at            :datetime
#  decided_at           :datetime
#  error                :text
#  proposal             :jsonb            not null
#  proposed_at          :datetime
#  question             :text
#  request              :text             not null
#  status               :integer          default("drafting"), not null
#  summary              :text
#  created_at           :datetime         not null
#  updated_at           :datetime         not null
#  activity_id          :bigint
#  byte_conversation_id :bigint
#  session_id           :uuid             not null
#  task_id              :bigint
#  user_id              :bigint           not null
#
class JilDraft < ApplicationRecord
  belongs_to :user
  belongs_to :byte_conversation, optional: true
  belongs_to :task, optional: true

  enum :status, {
    drafting: 0,
    asking:   1,
    proposed: 2,
    applied:  3,
    rejected: 4,
    failed:   5,
    undone:   6,
  }, prefix: :status
  enum :action, { create: 0, update: 1, delete: 2 }, prefix: :action

  # The task columns a draft can set. Everything else on a task is left as
  # the editor keeps it.
  FIELDS = %w[name description listener cron code enabled].freeze

  scope :unclosed, -> { where(closed_at: nil) }

  before_validation { self.session_id ||= SecureRandom.uuid }

  def settled?
    status_applied? || status_rejected? || status_undone?
  end

  # Every change one drafting session proposed, this one included: a request
  # that touches several tasks is one session and a card for each.
  def family
    JilDraft.where(user_id: user_id, session_id: session_id)
  end

  def closed?
    closed_at.present?
  end

  # What it's about, for a person: the task's name as it would be after the
  # change, or as it is.
  def title
    proposal.to_h["name"].presence || task&.name.presence || "a new task"
  end

  # The task's columns as they'd be after the change. An update starts from
  # the task as it was when the change was proposed, so a field the draft
  # didn't mention reads as unchanged rather than blank.
  def after
    return {} if action_delete?

    before.to_h.merge(proposal.to_h.slice(*FIELDS))
  end

  # The schema.txt the session drafts against: a feature build's branch copy,
  # handed over with the request so the task can use what that branch adds,
  # or nil for the deployed one. Read from any draft in the session, so every
  # draft the session works on is checked the same way.
  def session_schema
    return branch_schema if branch_schema.present?

    session = JilDraft.where(user_id: user_id, session_id: session_id)
    session.where.not(branch_schema: nil).pick(:branch_schema)
  end
end

# == Schema Information
#
# Table name: handoffs
#
#  id               :bigint           not null, primary key
#  error            :text
#  host             :string
#  name             :string           not null
#  paths            :jsonb            not null
#  sha              :string           not null
#  shipped_at       :datetime
#  taken_at         :datetime
#  title            :string           not null
#  created_at       :datetime         not null
#  updated_at       :datetime         not null
#  feature_build_id :bigint
#  user_id          :bigint           not null
#

# Work `bin/handoff` took off a checkout and gave to a Feature Builder. It is
# recorded before anything is sent, and its chip stays on Familiar's hero until
# the build that has it is live, so a handoff can't go quiet on the way.
#
# `name` is the snapshot's name everywhere it lives: refs/handoff/<name> on the
# Mini, and a branch of that name on the laptop, which keeps the original until
# this is `shipped_at`.
#
# `taken_at` is the builder saying it has merged the snapshot into its branch
# (`builder-pr took`). Until then the work has only been delivered, and a build
# that merges without taking it has shipped without it.
class Handoff < ApplicationRecord
  belongs_to :user
  belongs_to :feature_build, optional: true

  validates :name, :title, :sha, presence: true

  after_commit :show!

  # The chip each stage draws: its name, its BackgroundProcess state, and its
  # colour. Every stage before `shipped` is `waiting`, the one state the strip
  # never ages out or calls stalled, since a PR can sit in review for days and
  # the chip has to be there when it's looked for.
  STAGES = {
    unsent:    ["Handoff not sent", :waiting, :amber],
    sent:      ["Handoff sent", :waiting, :blue],
    building:  ["Handoff building", :waiting, :blue],
    review:    ["Handoff in review", :waiting, :amber],
    approved:  ["Handoff approved", :waiting, :blue],
    deploying: ["Handoff deploying", :waiting, :blue],
    stopped:   ["Handoff stopped", :waiting, :amber],
    stranded:  ["Handoff stranded", :failed, :red],
    shipped:   ["Handoff shipped", :finished, :green],
  }.freeze

  # The build the work is with now: a session started to carry one on has it
  # from there.
  def current_build
    build = feature_build
    build = build.latest_child while build&.latest_child
    build
  end

  def stage
    return :shipped if shipped_at
    return :stranded if stranded_reason

    build = current_build
    return :unsent if build.nil?
    return :deploying if build.merge_sha.present?
    return :stopped if build.status_stopped?
    return :sent if taken_at.nil?
    return :building if build.pr_url.blank?

    [:review, :answer].include?(MergeQueue.state(build)) ? :review : :approved
  end

  # Why the work can't get where it was going without someone stepping in, or
  # nil while it still can.
  def stranded_reason
    return error if error.present?

    build = current_build
    return if build.nil?
    return "Build couldn't start" if build.status_failed?
    return "Merged without taking it" if build.merge_sha.present? && taken_at.nil?

    "Build ended unmerged" if build.status_finished? && build.merge_sha.blank?
  end

  # A build's change to anything can move the stage: the chip is repainted,
  # and a merge that has gone live is recorded, once, as the end of it.
  def refresh!
    build = current_build
    return show! unless shipped_at.nil? && taken_at && build && live?(build)

    update!(shipped_at: Time.current)
  end

  def live?(build)
    return false if build.merge_sha.blank?

    build.lands? ? build.deployed_at.present? : build.pulled_at.present?
  end

  def show!
    label, state, color = STAGES.fetch(stage)
    BackgroundProcess.note(
      user:     user,
      key:      chip_key,
      name:     label,
      state:    state,
      detail:   stranded_reason || "Kept on #{name}",
      links:    [{ label: title, url: link }],
      source:   :handoff,
      metadata: { color: color },
    )
  rescue StandardError => e
    Rails.logger.warn("[Handoff] #{name} chip failed: #{e.class}: #{e.message}")
  end

  def chip_key
    "handoff:#{id}"
  end

  def link
    current_build&.pr_url.presence || Rails.application.routes.url_helpers.system_claude_url
  end

  # What `bin/handoff --list` prints, and what decides whether the laptop's
  # branch can go: only once it is shipped.
  def summary
    {
      name:     name,
      title:    title,
      stage:    stage,
      build_id: current_build&.id,
      pr_url:   current_build&.pr_url,
      reason:   stranded_reason,
      shipped:  shipped_at.present?,
    }
  end
end

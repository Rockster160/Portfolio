# == Schema Information
#
# Table name: model_prints
#
#  id              :bigint           not null, primary key
#  copies          :integer          default(1), not null
#  error           :string
#  finished_at     :datetime
#  name            :string           not null
#  path            :string
#  queue_item      :string
#  seconds         :integer
#  settings        :jsonb            not null
#  started_at      :datetime
#  status          :integer          default("waiting"), not null
#  timing          :integer          default("queued"), not null
#  created_at      :datetime         not null
#  updated_at      :datetime         not null
#  conversation_id :bigint
#  user_id         :bigint           not null
#

# A 3D model on its way to the printer: kept here, sliced and uploaded to the
# printer by the Mac Mini (~/code/Byte/model_prints.rb), then queued or started
# through Home Assistant (ModelPrints::Placement).
#
# `waiting` until the Mini has sliced it. `sliced` means it is on the printer's
# storage and `path` is its name there. `placing` is held only while Home Assistant
# is being asked, so a repeated job can never ask twice and print it twice.
class ModelPrint < ApplicationRecord
  include Dispellable

  # Everything but `started_at` moves by itself on the way to the queue. That one
  # is left in, so a print already on the bed is kept, and the reply says so.
  dispellable(
    label:  ->(print) { "#{print.name} print" },
    ignore: [:status, :path, :seconds, :queue_item, :error, :finished_at, :conversation_id],
  )

  belongs_to :user
  belongs_to :conversation, optional: true

  has_one_attached :file

  # Each one starts right away when nothing is printing or in line. Otherwise `queued`
  # goes last, `up_next` goes first, and `now` starts ahead of the line if it can.
  enum :timing, { queued: 0, up_next: 1, now: 2 }, prefix: :print
  enum :status, { waiting: 0, sliced: 1, placing: 2, done: 3, failed: 4 }, default: :waiting

  QUALITIES = [:draft, :normal, :fine, :ultra].freeze
  ADHESIONS = [:none, :raft, :skirt, :brim].freeze
  MAX_COPIES = 20

  URL_TTL = 12.hours
  # How long a job waits for a Mini that's off before it's let go.
  WAITING_FOR = 2.days

  validates :name, presence: true
  validates :copies, numericality: { in: 1..MAX_COPIES }

  scope :still_waiting, -> { waiting.where(created_at: WAITING_FOR.ago..) }

  after_destroy_commit :leave_queue

  # A name that is safe as a file name everywhere it goes on the way.
  def self.file_stem(name)
    stem = ::File.basename(name.to_s, ".*").gsub(/[^A-Za-z0-9_-]+/, "_")
    stem.gsub(/_{2,}/, "_").gsub(/\A[_-]+|[_-]+\z/, "").first(60).presence || "model"
  end

  def relay_payload
    {
      id:        id,
      name:      name,
      extension: ModelFiles.extension(file.filename.to_s),
      url:       file.url(expires_in: URL_TTL),
      settings:  settings,
    }
  end

  # The Mini has it on the printer. False when this was already answered.
  def receive!(path:, seconds:)
    kept = with_lock {
      next false unless waiting?

      update!(status: :sliced, path: path, seconds: seconds)
    }
    ModelPrintPlaceWorker.perform_async(id) if kept
    kept
  end

  def fail!(error)
    kept = with_lock {
      next false unless waiting? || placing?

      update!(status: :failed, error: error.to_s.truncate(300), finished_at: Time.current)
    }
    ModelPrints.tell(self, "Couldn't print **#{name}**: #{self.error}") if kept
    kept
  end

  private

  def leave_queue
    return if queue_item.blank? || started_at.present?

    PrinterCommand.ask(user, :print_queue_remove, { id: queue_item })
  rescue PrinterCommand::Unreachable => e
    Rails.logger.warn("[ModelPrint] #{id} is still on the print queue: #{e.message}")
  end
end

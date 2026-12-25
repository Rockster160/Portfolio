# == Schema Information
#
# Table name: timer_pages
#
#  id          :bigint           not null, primary key
#  icon        :string
#  icon_color  :string
#  icon_png    :binary
#  layout_mode :integer          default("auto"), not null
#  meta        :jsonb            not null
#  name        :text             default(""), not null
#  sections    :jsonb            not null
#  slug        :text             not null
#  sort_order  :integer          default(0), not null
#  created_at  :datetime         not null
#  updated_at  :datetime         not null
#  user_id     :bigint           not null
#
class TimerPage < ApplicationRecord
  include Dispellable, HomeScreenIcon

  # The familiar's page and the kitchen's are made the first time something needs
  # them, so a dispel of that first thing leaves them be. `meta` holds settings
  # and orders that move by themselves, never what a dispel is putting back.
  dispellable label: ->(page) { "#{page.name.presence || page.slug} timer page" },
    ignore: [:meta, :sort_order, :icon_png],
    skip:   ->(page) { [Familiar::Timers::PAGE_SLUG, KitchenBoard::PAGE_SLUG].include?(page.slug) }

  LAYOUT_MODES = { auto: 0, manual: 1, list_rings: 2, list_rows: 3 }.freeze
  enum :layout_mode, LAYOUT_MODES

  belongs_to :user
  has_many :timers, dependent: :destroy
  has_many :share_tokens, class_name: "TimerShareToken", dependent: :destroy
  has_many :page_buttons, -> { order(:sort_order, :id) }, class_name: "TimerPageButton", dependent: :destroy
  has_many :quick_buttons, class_name: "TimerQuickButton", dependent: :destroy

  validates :slug, presence: true, uniqueness: { scope: :user_id, message: "is already used by another page" }
  validates :slug, exclusion: { in: [Familiar::Timers::PAGE_SLUG] }, unless: :familiar?

  scope :ordered, -> { order(:sort_order, :id) }

  after_update_commit :refresh_kitchen, if: -> { slug == KitchenBoard::PAGE_SLUG }
  # The pages a person made. The familiar keeps its timers on a page of its own,
  # which never shows among them.
  scope :listed,  -> { where.not(slug: Familiar::Timers::PAGE_SLUG) }

  def familiar?
    slug == Familiar::Timers::PAGE_SLUG && meta.to_h["familiar"].present?
  end

  # Shallow-merge into `meta` so callers can patch a subset without
  # nuking unrelated keys. Keys are stringified by jsonb anyway; we
  # leave that conversion to PG rather than pre-massaging.
  def merge_meta!(patch)
    return self if patch.blank?

    update!(meta: (meta || {}).merge(patch.stringify_keys))
  end

  private

  # The kitchen's settings, buttons and orders are this page's meta, so its
  # screens redraw when they change. A recipe sent to it is handed over on its
  # own, so holding or taking one redraws nothing.
  def refresh_kitchen
    before, after = saved_changes["meta"]
    return if before.to_h.except("sent_recipes") == after.to_h.except("sent_recipes")

    KitchenBoard.changed!([user_id])
  end
end

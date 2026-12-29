# The series form sends a whole rule and knows nothing of the dates deleted from it, so a rule that
# arrives without them keeps the ones the series has.
module KeepsExcludedDates
  extend ActiveSupport::Concern

  private

  def keep_excluded_dates(attrs, schedule)
    attrs = attrs.to_h.with_indifferent_access
    return attrs if attrs[:recurrence].blank? || attrs[:recurrence].key?(:excluded_dates)

    kept = schedule.excluded_dates.map(&:iso8601).sort
    return attrs if kept.empty?

    attrs.merge(recurrence: attrs[:recurrence].merge(excluded_dates: kept))
  end
end

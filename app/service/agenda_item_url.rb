# The address that opens the Agenda on an event's day with its details up.
module AgendaItemUrl
  module_function

  def for(item, user)
    # An all-day event is on its calendar's date, wherever the person looking is.
    date = item.all_day? ? item.occurrence_date : item.start_at.in_time_zone(user.timezone).to_date
    "/agenda?#{{ date: date.iso8601, item: item.display_id }.to_query}"
  end
end

# A list's socket streams only to someone the list is shared with. The channel
# id is "list_<id>", taken from the page, so it is checked against the
# person's own lists rather than trusted.
module ListStream
  extend ActiveSupport::Concern

  private

  def stream_list(suffix)
    return reject if subscribed_list.nil?

    stream_from "list_#{subscribed_list.id}_#{suffix}"
  end

  def subscribed_list
    return @subscribed_list if defined?(@subscribed_list)

    list_id = params[:channel_id].to_s[/\Alist_(\d+)\z/, 1]
    @subscribed_list = list_id && current_user&.lists&.find_by(id: list_id)
  end
end

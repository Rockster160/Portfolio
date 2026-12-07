# One line per list a person can see, in their own order: enough to draw the
# lists index, a widget button or a long-press menu entry, and to tell whether
# a copy a device holds has moved (`version`).
class ListSummaries
  MENU_SIZE = 4

  include Rails.application.routes.url_helpers

  def self.for(user, base_url:)
    new(user, base_url:).call
  end

  def initialize(user, base_url:)
    @user = user
    @base_url = base_url
  end

  def call
    memberships = user.user_lists.index_by(&:list_id)
    lists = user.ordered_lists.to_a
    counts = ListItem.where(list_id: lists.map(&:id)).group(:list_id).count

    lists.map { |list|
      {
        id:            list.id,
        name:          list.name,
        url:           "#{base_url}#{list_path(list)}",
        icon:          list.icon,
        color:         list.icon_color,
        icon_png_url:  icon_url(list),
        unchecked:     counts[list.id].to_i,
        important:     list.important?,
        menu_position: memberships[list.id]&.menu_position,
        show_count:    memberships[list.id]&.show_count != false,
        version:       list.version.to_i,
      }
    }
  end

  private

  attr_reader :user, :base_url

  def icon_url(list)
    return unless list.icon?

    "#{base_url}#{icon_list_path(list, key: list.install_token, v: list.updated_at.to_i)}"
  end
end

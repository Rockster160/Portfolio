module Familiar
  # A list's name as a markdown link to the list, for the receipt and hint lines
  # under a list row, the only parts of a row that render markdown. By id, as
  # the lists context links them, so a rename doesn't break a link already sent.
  module ListLink
    module_function

    def markdown(list)
      return "" if list.nil?

      url = Familiar::AppPages.url_for(Rails.application.routes.url_helpers.list_path(list.id))
      "[#{list.name.to_s.delete("[]")}](#{url})"
    end
  end
end

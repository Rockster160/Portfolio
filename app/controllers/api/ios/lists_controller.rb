# The person's lists as the Lists app's widgets and long-press menu draw them.
class Api::Ios::ListsController < Api::Ios::BaseController
  def index
    render json: { lists: ListSummaries.for(current_user, base_url: request.base_url) }
  end
end

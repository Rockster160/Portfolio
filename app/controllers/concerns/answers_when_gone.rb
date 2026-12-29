# The app sends its changes in order and waits on each answer, so one to something that's been
# deleted needs an answer of its own rather than the login page. Deleting it again is already done.
module AnswersWhenGone
  extend ActiveSupport::Concern

  included do
    rescue_from ActiveRecord::RecordNotFound, with: :answer_gone
  end

  private

  def answer_gone
    return head(:no_content) if action_name == "destroy"

    render json: { errors: ["It's been deleted, or it isn't on a calendar of yours"] }, status: :not_found
  end
end

# What the Inventory pages answer when somebody asks for a box they can't open,
# or to do something with one that they may not. The page sends JSON, which has
# to hear so rather than being sent off to the login page.
module AnswersForBoxes
  extend ActiveSupport::Concern

  included do
    rescue_from BoxAccess::Refused do |error|
      render json: { error: error.message.upcase_first }, status: :unprocessable_entity
    end

    rescue_from ActiveRecord::RecordInvalid do |error|
      render json: { error: error.record.errors.full_messages.first }, status: :unprocessable_entity
    end

    rescue_from ActiveRecord::RecordNotFound do
      next rescue_login unless request.format.json?

      render json: { error: "That box isn't in the inventory any more" }, status: :not_found
    end
  end
end

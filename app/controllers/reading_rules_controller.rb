# Rules on a key or a prefix, created, edited and removed from the readings
# page as they change.
class ReadingRulesController < ApplicationController
  before_action :authorize_user
  before_action :set_rule, only: [:update, :destroy]

  def create
    save(::ReadingRule.new(user: current_user))
  end

  def update
    save(@rule)
  end

  def destroy
    @rule.destroy!
    render json: { deleted: @rule.id }
  end

  private

  def save(rule)
    if rule.update(rule_params)
      render json: {
        id:        rule.id,
        pattern:   rule.pattern,
        mode:      rule.mode,
        threshold: rule.threshold&.to_f,
      }
    else
      render json: { message: rule.errors.full_messages.to_sentence }, status: :unprocessable_entity
    end
  end

  # A trailing dot is read as the prefix it was typed as, and a cleared
  # threshold as no threshold.
  def rule_params
    params.expect(reading_rule: [:pattern, :mode, :threshold]).tap { |permitted|
      if permitted.key?(:pattern)
        permitted[:pattern] = permitted[:pattern].to_s.strip.delete_suffix(".")
      end
      permitted[:threshold] = permitted[:threshold].presence if permitted.key?(:threshold)
    }
  end

  def set_rule
    @rule = ::ReadingRule.find_by!(user: current_user, id: params[:id])
  end
end

# A key's name and unit, saved as they're typed, and deleting a key with every
# row it holds.
class ReadingKeysController < ApplicationController
  before_action :authorize_user
  before_action :set_key

  def update
    if @key.update(params.expect(reading_key: [:name, :unit]))
      render json: { name: @key.name, unit: @key.unit }
    else
      render json: { message: @key.errors.full_messages.to_sentence }, status: :unprocessable_entity
    end
  end

  def destroy
    @key.destroy!
    render json: { deleted: @key.id }
  end

  private

  def set_key
    @key = ::ReadingKey.find_by!(user: current_user, id: params[:id])
  end
end

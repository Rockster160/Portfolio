# Write-only: a value goes in and never comes back out to the page. Saving a
# name that already exists replaces its value. Editing renames it, and rolls the
# value only when a new one is given.
class Arcana::CiphersController < ApplicationController
  before_action :authorize_user

  def index
    @ciphers = current_user.ciphers.ordered
  end

  def edit
    @cipher = current_user.ciphers.find(params[:id])
  end

  def create
    name = params[:name].to_s.squish
    cipher = current_user.ciphers.named(name) || current_user.ciphers.new(name: name)

    if cipher.update(value: params[:secret].to_s.strip)
      redirect_to :arcana_ciphers, notice: "Saved #{cipher.name}"
    else
      redirect_to :arcana_ciphers, alert: cipher.errors.full_messages.to_sentence
    end
  end

  def update
    @cipher = current_user.ciphers.find(params[:id])
    @cipher.name = params[:name].to_s.squish
    value = params[:secret].to_s.strip
    @cipher.value = value if value.present?

    if @cipher.save
      redirect_to :arcana_ciphers, notice: "Saved #{@cipher.name}"
    else
      flash.now[:alert] = @cipher.errors.full_messages.to_sentence
      render :edit, status: :unprocessable_entity
    end
  end

  def destroy
    cipher = current_user.ciphers.find(params[:id])
    cipher.destroy

    redirect_to :arcana_ciphers, notice: "Removed #{cipher.name}"
  end
end

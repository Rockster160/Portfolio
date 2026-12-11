# One instance of an archetype, live: each control makes one change through
# Enchantments::Engine and comes back to the page as it now stands.
class Arcana::InstancesController < ApplicationController
  NUDGE = 15.minutes

  before_action :authorize_user
  before_action :set_object, except: :create
  rescue_from ::Enchantments::Error, with: :refused

  def show
    @archetype = @object.archetype
    @spec = @object.spec
    @engine = ::Enchantments::Engine.new(@object)
    @view = @engine.view
  end

  def create
    archetype = current_user.archetypes.find(params[:archetype_id])
    object = ::Enchantments::Engine.create!(current_user, archetype, params[:name].to_s.strip)
    redirect_to arcana_instance_path(object)
  rescue ::ActiveRecord::RecordInvalid => e
    redirect_to arcana_archetype_path(archetype), alert: e.record.errors.full_messages.to_sentence
  rescue ::Enchantments::Error => e
    redirect_to arcana_archetype_path(archetype), alert: e.message
  end

  def destroy
    archetype = @object.archetype
    engine.destroy!
    redirect_to arcana_archetype_path(archetype)
  end

  def shift
    done = engine.shift!(params[:shift])
    back(done ? nil : "#{params[:shift]} can't happen right now")
  end

  def force
    engine.force!(params[:enchantment], params[:form])
    back
  end

  def trait
    engine.set_trait!(params[:name], params[:value])
    back
  end

  def reset
    engine.reset_trait!(params[:name])
    back
  end

  def timer
    name = params[:name]
    case params[:do].to_s.to_sym
    when :earlier then engine.move_timer!(name, -NUDGE)
    when :later then engine.move_timer!(name, NUDGE)
    when :set then engine.set_timer!(name, params[:at])
    when :skip then engine.skip_timer!(name)
    when :restart then engine.restart_timer!(name)
    end
    back
  end

  private

  def set_object
    @object = current_user.instances.find(params[:id])
  end

  def engine
    @engine ||= ::Enchantments::Engine.new(@object)
  end

  def back(alert=nil)
    redirect_to arcana_instance_path(@object), alert: alert
  end

  def refused(error)
    back(error.message)
  end
end

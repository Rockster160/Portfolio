# One instance of a Jil class, live: each control makes one change through
# StateMachines::Engine and comes back to the page as it now stands.
class Jil::ObjectsController < ApplicationController
  NUDGE = 15.minutes

  before_action :authorize_user
  before_action :set_object, except: :create
  rescue_from ::StateMachines::Error, with: :refused

  def show
    @klass = @object.jil_class
    @spec = @object.spec
    @engine = ::StateMachines::Engine.new(@object)
    @view = @engine.view
  end

  def create
    klass = current_user.jil_classes.find(params[:class_id])
    object = ::StateMachines::Engine.create!(current_user, klass, params[:name].to_s.strip)
    redirect_to jil_object_path(object)
  rescue ::ActiveRecord::RecordInvalid => e
    redirect_to jil_class_path(klass), alert: e.record.errors.full_messages.to_sentence
  rescue ::StateMachines::Error => e
    redirect_to jil_class_path(klass), alert: e.message
  end

  def destroy
    klass = @object.jil_class
    engine.destroy!
    redirect_to jil_class_path(klass)
  end

  def fire
    done = engine.fire!(params[:event])
    back(done ? nil : "#{params[:event]} can't happen right now")
  end

  def force
    engine.force!(params[:machine], params[:state])
    back
  end

  def value
    engine.set_value!(params[:name], params[:value])
    back
  end

  def reset
    engine.reset_value!(params[:name])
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
    @object = current_user.jil_objects.find(params[:id])
  end

  def engine
    @engine ||= ::StateMachines::Engine.new(@object)
  end

  def back(alert=nil)
    redirect_to jil_object_path(@object), alert: alert
  end

  def refused(error)
    back(error.message)
  end
end

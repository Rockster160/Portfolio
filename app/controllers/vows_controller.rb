class VowsController < ApplicationController
  skip_before_action :verify_authenticity_token
  before_action :authorize_user_or_guest

  def index
    @events = current_user.vows.not_started.order(execute_at: :asc).page(params[:page]).per(50)
    # @events = @events.query(params[:q]) if params[:q].present?
    # @events = @events.where(user: current_user) # Query loses user scope

    serialize @events
  end

  def show
    @event = current_user.vows.find(params[:id])

    respond_to do |format|
      format.json { render json: @event }
      format.html
    end
  end

  def create
    event = current_user.vows.create!(event_params)
    ::Arcana::Vows.update(event) # Schedules the job
    ::Arcana::Vows.broadcast(event, :created)

    respond_to do |format|
      format.json {
        if event.persisted?
          head :ok
        else
          SlackNotifier.notify(event.errors.full_messages.join("\n"))
          head :unprocessable_entity
        end
      }

      format.html {
        flash[:alert] = "Failed to create event: #{event.errors.full_messages.join(" | ")}" unless event.valid?
        redirect_to action_events_path
      }
    end
  end

  def update
    event = current_user.vows.find(params[:id])
    event.update(event_params)
    ::Arcana::Vows.update(event)
    ::Arcana::Vows.broadcast(event, :updated)
  end

  def destroy
    current_user.vows.find_by(id: params[:id])&.tap { |event|
      ::Arcana::Vows.release(event)
      event.destroy
      ::Arcana::Vows.broadcast(event, :released)
    }

    redirect_to request.referer || action_events_path
  end

  private

  def safeparse_time(time)
    return Time.current if time.blank?

    if time.is_a?(String)
      begin
        return Time.zone.parse(time)
      rescue StandardError
        return Time.current
      end
    else
      time
    end
  end

  def event_params
    (params[:action_event] || params).to_unsafe_h.slice(
      :name, :invoke, :execute_at,
      :data
    ).tap { |whitelist|
      whitelist[:execute_at] = safeparse_time(whitelist[:execute_at])
      whitelist.delete(:data).presence&.tap { |json|
        json = json.to_s.gsub(/\n?\s*(\w+):/, ' "\1":')
        json = BetterJsonSerializer.load(json)
        whitelist[:data] = json if json.is_a?(::Hash) || json.is_a?(::Array)
      }
    }
  end
end

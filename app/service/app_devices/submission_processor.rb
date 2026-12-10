module AppDevices
  # One thing the phone app queued — a command, a Buddy message, a trigger, a
  # task press, a list tick, a log, an answer — received and carried out
  # exactly once.
  #
  # The app retries until it hears back, so the same item can arrive several
  # times (a response lost on the way back looks like a failure to the phone).
  # The item's own uuid is the identity: the second arrival gets the first one's
  # result and does nothing.
  class SubmissionProcessor
    # A press older than this is filed at the time it happened but never
    # stamped onto a Buddy message, which orders its thread by creation time.
    MESSAGE_BACKDATE_LIMIT = 1.day
    # A press sent to wait for its answer was given up on by the phone well
    # before this, so one arriving later is refused rather than run late. A
    # garage door opening a minute after it was asked for is worse than not.
    WAIT_LIMIT = 1.minute
    # Where a press came from, as an interaction source. Anything else the app
    # sends (a widget, the watch, a notification button) is a person in the
    # app; the battery and location reports are the phone on its own.
    INTERACTION_SOURCES = {
      hot_link:         :hot_link,
      hot_link_page:    :hot_link,
      widget_hot_links: :hot_link,
      intent:           :shortcut,
      intent_queue:     :shortcut,
      battery:          :webhook,
      location:         :webhook,
    }.freeze

    def self.call(**)
      new(**).call
    end

    # A press from a hot link page has no phone behind it, only the person.
    def initialize(params:, device: nil, user: device&.user)
      @device = device
      @user = user
      @params = params.to_h.deep_symbolize_keys
    end

    # Returns [submission, duplicate?].
    def call
      existing = AppDeviceSubmission.find_by(uuid: uuid)
      return [existing, true] if existing

      if waited? && pressed_at < WAIT_LIMIT.ago
        ago = ActiveSupport::Duration.build((Time.current - pressed_at).round).inspect
        raise ArgumentError, "Not run: it arrived #{ago} after it was pressed"
      end

      submission = create_submission
      return [AppDeviceSubmission.find_by!(uuid: uuid), true] if submission.nil?

      Interaction.start(user, source: interaction_source, label: interaction_label, parent: nil) {
        process(submission)
      }
      [submission, false]
    end

    private

    attr_reader :device, :user, :params

    def uuid = params[:id].to_s.downcase
    def kind = params[:kind].to_s
    def key = params[:key].to_s.presence
    def text = params[:text].to_s.strip.presence
    def data = params[:data].is_a?(Hash) ? params[:data] : {}

    def waited? = ActiveModel::Type::Boolean.new.cast(params[:wait])

    def interaction_source
      INTERACTION_SOURCES.fetch(params[:source].to_s.to_sym, :app)
    end

    # A hot link is called what its title says; anything else by its words. A
    # task or routine press is named by the task once it runs, rather than by
    # the id the phone sent.
    def interaction_label
      value = key || text
      link = Array(user.hot_links).find { |hot_link|
        hot_link = hot_link.to_h.with_indifferent_access
        swaps = hot_link[:instead].to_h.values.map { |swap| swap.to_h.with_indifferent_access[:action] }
        [hot_link[:action], *swaps].any? { |action|
          action.to_h[:kind].to_s == kind && action.to_h[:value].to_s == value.to_s
        }
      }
      title = link.to_h.with_indifferent_access[:title].presence
      title || (text || key unless kind.in?(%w[task routine]))
    end

    def pressed_at
      @pressed_at ||= (Time.zone.parse(params[:pressed_at].to_s) rescue nil) || Time.current
    end

    # Two copies racing each other: the loser reports the winner's row. One that
    # checks after the winner has saved is stopped by the uuid validation, and
    # one that checks while the winner is still saving, by the unique index.
    def create_submission
      AppDeviceSubmission.create!(
        app_device: device,
        user:       user,
        uuid:       uuid,
        kind:       kind,
        key:        key,
        text:       text,
        data:       data,
        pressed_at: pressed_at,
        source:     params[:source].to_s.presence,
      )
    rescue ActiveRecord::RecordNotUnique
      nil
    rescue ActiveRecord::RecordInvalid => e
      raise unless e.record.errors.of_kind?(:uuid, :taken)

      nil
    end

    def process(submission)
      response = Time.use_zone(params[:timezone].presence || user.timezone) {
        case kind.to_sym
        when :command then run_command
        when :buddy then send_buddy(submission)
        when :trigger then fire_trigger
        when :task then run_task
        when :routine then run_routine
        when :list_toggle then toggle_list
        when :list_change then change_list
        when :log then EventLog.log!(user, name: key, notes: text, at: pressed_at)
        when :unlog then EventLog.take_back!(user, name: key, at: pressed_at)
        when :answer then answer
        when :timer then control_timer
        end
      }
      submission.update!(
        status:       :processed,
        response:     response.presence,
        processed_at: Time.current,
      )
    rescue StandardError => e
      error = "#{e.class}: #{e.message}"
      Rails.logger.warn("[APP_DEVICE] submission #{uuid} (#{kind}) failed: #{error}")
      submission.update!(status: :failed, error: error.first(500), processed_at: Time.current)
    end

    def base_data
      {
        pressed_at: pressed_at.iso8601,
        device:     device&.name,
        device_id:  device&.id,
        page:       params[:page].to_s.presence,
        source:     params[:source].to_s.presence,
      }.compact
    end

    def trigger!(scope, payload)
      ::Jil.trigger(user, scope, payload, auth: :trigger, auth_id: user.id)
    end

    def run_command
      raise ArgumentError, "a command needs words" if text.blank?

      trigger!(:ios_command, base_data.merge(text: text))
      result = ::Jarvis.command(user, text, at: pressed_at)
      Array.wrap(result).first.to_s
    end

    def send_buddy(submission)
      signed_ids = Array(data[:attachment_signed_ids]).map(&:to_s).compact_blank
      raise ArgumentError, "a message needs words or a photo" if text.blank? && signed_ids.empty?

      conversation = conversation_for_buddy
      raise ArgumentError, "there is no Buddy conversation to send to" if conversation.nil?
      # A slash command held from the Buddy page's queue is the page's to carry
      # out, and its copy there sends it the next time Buddy opens.
      if params[:source].to_s == "byte" && ::ByteMessageIntake.slash_command?(text.to_s)
        return "Left for Buddy to send"
      end

      created = pressed_at > MESSAGE_BACKDATE_LIMIT.ago ? pressed_at : Time.current
      message = ::ByteMessageIntake.call(
        user:                  user,
        conversation:          conversation,
        body:                  text.to_s,
        metadata:              { source: params[:source].presence || :ios, local_id: uuid },
        created_at:            created,
        attachment_signed_ids: signed_ids,
        reply_to:              data[:reply_to].presence,
      )
      raise ArgumentError, "the message was refused" if message.nil?

      submission.update!(message_id: message.id)
      nil
    end

    def conversation_for_buddy
      requested = data[:conversation_id].presence
      found = user.byte_conversations.active.find_by(id: requested) if requested
      found || ::ByteConversation.primary_for(user)
    end

    # The key is read the way /jil/trigger reads a Shortcut's string, so
    # "garage:direction:open" fires `garage` with a direction. Data sent beside
    # it wins over what the string says.
    def fire_trigger
      scope, from_key = ::Jil::TriggerString.parse(key)
      raise ArgumentError, "a trigger needs a key" if scope.blank?

      changes = batch? ? Array(data[:changes]).select { |change| change.is_a?(Hash) } : [data]
      changes.each { |change|
        change = from_key.deep_symbolize_keys.deep_merge(change)
        # The phone's own readings land in their stores; a page has none to send.
        payload = (
          if device
            DeviceData.call(device: device, key: scope, data: change, pressed_at: pressed_at)
          else
            change
          end
        )
        trigger!(scope, base_data.merge(payload))
      }
      batch? ? "Sent #{changes.length} #{scope}" : "Sent #{scope}"
    end

    # A first sync of a whole address book arrives in batches; each change is
    # still its own landing and its own trigger, as if it had come alone.
    def batch?
      data[:action].to_s == "batch"
    end

    def run_task
      task = user.accessible_tasks.find_by(id: key) || user.accessible_tasks.find_by(uuid: key)
      raise ArgumentError, "no task #{key}" if task.nil?

      run_as = task.user_id == user.id ? user : task.user
      ::Jil::Executor.async_call(
        run_as,
        task.code,
        data.merge(base_data),
        task:    task,
        auth:    :run,
        auth_id: user.id,
      )
      "Running #{task.name}"
    end

    def run_routine
      routine = user.buddy_routines.find_by(id: key)
      if routine.nil? && user.chore_household_id.present?
        routine = ::BuddyRoutine.where(user_id: user.chore_household_user_ids).find_by(id: key)
      end
      raise ArgumentError, "no routine #{key}" if routine.nil?
      raise ArgumentError, "#{routine.name} is turned off" unless routine.enabled?

      conversation = ::ByteConversation.primary_for(user)
      raise ArgumentError, "there is no Buddy conversation to run it in" if conversation.nil?

      ::Buddy::Routines.run!(routine, conversation: conversation)
      "Ran #{routine.name}"
    end

    # A widget's tick names the item by id. A hot link names it, and an item
    # the list doesn't have yet is added, the same as typed text is.
    def toggle_list
      list = user.lists.find_by(id: key) || user.lists.by_param(key).take
      raise ArgumentError, "no list #{key}" if list.nil?

      items = list.list_items.with_deleted
      return toggle_item(items.find(data[:item_id])) if data[:item_id].present?

      named = data[:item].to_s.strip.presence
      found = named && items.find_by("LOWER(name) = ?", named.downcase)
      return toggle_item(found) if found

      adding = named || text
      raise ArgumentError, "nothing to add" if adding.blank?

      list.list_items.add(adding)
      "Added #{adding} to #{list.name}"
    end

    # The Lists app's held copy of a change made on a list page, sent once the
    # app has gone to the background. The page may well have sent it already,
    # so it carries the page's own uuid and ListChanges does nothing the
    # second time.
    def change_list
      answer = ListChanges.apply!(user, data.merge(uuid: uuid, list_id: data[:list_id] || key))
      status = answer[:status]
      raise ArgumentError, "#{status} list change" if status.in?([:invalid, :missing])

      "#{answer[:duplicate] ? "Already" : status.to_s.capitalize} #{data[:kind]}"
    end

    def toggle_item(item)
      was_deleted = item.deleted?
      checked = !was_deleted
      checked = ::ActiveModel::Type::Boolean.new.cast(data[:checked]) if data.key?(:checked)
      item.checked = checked
      unless was_deleted == item.deleted?
        item.notify_jil(item.deleted? ? :removed : :added)
      end
      "#{item.deleted? ? "Checked" : "Unchecked"} #{item.name}"
    end

    TIMER_DONE = {
      pause:   "Paused",
      resume:  "Resumed",
      confirm: "Done with",
      cancel:  "Cancelled",
    }.freeze

    # A Live Activity's button, pressed with no signal and carried out once it
    # lands, the same as the button does online.
    def control_timer
      timer = user.timers.live.find_by(id: key) || ::Buddy::Timers.reachable(user, key)
      raise ArgumentError, "that timer is gone" if timer.nil?

      case text.to_s.to_sym
      when :pause
        timer.pause!
        timer.broadcast(reason: :paused)
      when :resume
        timer.resume!
        timer.broadcast(reason: :resumed)
      when :confirm then timer.confirm!
      when :cancel then ::Buddy::Timers.stop!(timer)
      else raise ArgumentError, "unknown timer button #{text}"
      end
      "#{TIMER_DONE[text.to_sym]} #{timer.name.presence || "the timer"}"
    end

    def answer
      reply = Answer.call(user: user, data: data)
      trigger!(:ios_notification_action, data.merge(base_data).merge(result: reply))
      reply
    end
  end
end

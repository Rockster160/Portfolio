class Arcana::Runes::PushNotification < Arcana::Runes::Base
  PERMIT_ATTRS = [:tag, :title, :body].freeze
  # The most buttons iOS shows on one notification.
  MAX_BUTTONS = 4

  def transmute(value)
    @casting.transmute(value, :Hash)
  end

  # [PushNotification]
  #   #notify(content(PushNotificationData))
  #   #dismiss(String:Tag)
  # *[PushNotificationData]
  #   #tag(String)
  #   #title(String)
  #   #body(Text)
  #   #buttons(content(PushNotificationButton))
  # *[PushNotificationButton]
  #   #button(String:"Label" String:"Scope" BR Hash?:"Data" Boolean?(false):"Ask for text")

  def execute(line)
    method_sym = line.methodname.to_s.underscore.gsub(/[^\w]/, "").to_sym
    case method_sym
    when *PERMIT_ATTRS
      case token_class(line.objname)
      when :PushNotificationData
        send(method_sym, *evalargs(line.args))
      else fallback(line)
      end
    else fallback(line)
    end
  end

  # [PushNotification]

  def notify(details)
    details = @casting.transmute(details, :Hash)
    payload = params(details).merge(phone_buttons(details[:buttons]))
    ::WebPushNotifications.send_to(@casting.user, payload, channel: :speak)
  end

  # Takes the notification with this tag off the phone app, with a silent push.
  # The home-screen web app keeps it: WebKit revokes the subscription of a web
  # app sent pushes that show nothing (see WebPushNotifications.send_to).
  def dismiss(tag)
    return if tag.blank?

    ::WebPushNotifications.send_to(@casting.user, { tag: tag, dismiss: true }, channel: :speak)
  end

  # [PushNotificationData]

  def tag(text)
    { tag: text }
  end

  def title(text)
    { title: text }
  end

  def body(text)
    { body: text }
  end

  # Kept as given until notify, which turns them into what the phone shows.
  def buttons(list)
    { buttons: Array.wrap(list).flatten.select { |button| button.is_a?(Hash) } }
  end

  # [PushNotificationButton]

  # A button on the notification in the phone app. Pressing it invokes `scope`
  # with `data`, plus `text` when the button asks for some; nothing opens.
  def button(label, scope, data=nil, ask=nil)
    {
      label:  label.to_s,
      invoke: scope.to_s,
      data:   @casting.transmute(data, :Hash),
      ask:    ask == true,
    }
  end

  private

  def params(details)
    details.slice(*PERMIT_ATTRS)
  end

  # What the phone shows (`actions`) and what each one does when pressed
  # (`button_actions`, keyed by the action's id). Both ride in `data`, which a
  # browser never draws buttons from, since it has nothing to do when pressed.
  def phone_buttons(list)
    list = Array.wrap(list).select { |button| button.is_a?(Hash) && button[:invoke].present? }
    return {} if list.empty?

    list = list.first(MAX_BUTTONS).each_with_index.map { |button, index| ["button_#{index}", button] }
    actions = list.map { |id, button|
      { id: id, title: button[:label], input: (true if button[:ask]) }.compact
    }
    pressed = list.to_h.transform_values { |button|
      { kind: :invocation, value: button[:invoke], data: button[:data] }
    }
    { data: { actions: actions, button_actions: pressed } }
  end
end

class Arcana::Runes::Whisper < Arcana::Runes::Base
  def transmute(value)
    @casting.transmute(value, :Hash)
  end

  # [Whisper]
  #   #notifySelf(String:"Title" String?:"Body" String?:"Tag" String?:"Icon")
  #   #notifyAll(String:"Title" String?:"Body" String?:"Tag" String?:"Icon")
  #   #dismiss(String:"Tag")

  # `icon` is a root-relative path under public/ — the service worker fetches it
  # by URL, so an /assets/ digest path or a data: URI will not do. Blank falls
  # through to the Whisper default in send_to_whisper.
  def notifySelf(title, body=nil, tag=nil, icon=nil)
    payload = { title: title, users: [@casting.user] }
    payload[:body] = body if body.present?
    payload[:tag] = tag if tag.present?
    payload[:icon] = icon if icon.present?

    ::WebPushNotifications.send_to_whisper(payload)
  end

  def notifyAll(title, body=nil, tag=nil, icon=nil)
    payload = { title: title }
    payload[:body] = body if body.present?
    payload[:tag] = tag if tag.present?
    payload[:icon] = icon if icon.present?

    ::WebPushNotifications.send_to_whisper(payload)
  end

  # Takes the notification with this tag off every phone with the app. The
  # home-screen web app keeps it: see Arcana::Runes::PushNotification#dismiss.
  def dismiss(tag)
    return if tag.blank?

    ::WebPushNotifications.send_to_whisper({ tag: tag, dismiss: true })
  end
end

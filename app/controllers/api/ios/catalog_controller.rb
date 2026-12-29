# Everything a hot link, widget or intent on the phone can point at, in one
# request, so the app's pickers work offline from the last copy.
class Api::Ios::CatalogController < Api::Ios::BaseController
  # iOS monitors at most twenty regions per app.
  MAX_PLACES = 20
  PLACE_RADIUS = 150

  def show
    render json: {
      lists:                   lists,
      spells:                  spells,
      rituals:                 rituals,
      hearths:                 hearths,
      panels:                  panels,
      progress_sources:        progress_sources,
      agendas:                 agendas,
      conversations:           conversations,
      places:                  places,
      primary_conversation_id: Conversation.primary_for(current_user)&.id,
      web_paths:               {
        familiar: familiar_url("/"),
        hearth:   familiar_url("/hearth"),
        agenda:   absolute("/agenda"),
        lists:    absolute("/lists"),
        timers:   absolute("/timers"),
        summons:  absolute("/summons"),
        arcana:   absolute("/arcana/spells"),
        devices:  absolute("/account/app_devices"),
      },
    }
  end

  private

  def item(id, name, subtitle: nil, icon: nil, color: nil)
    {
      id:       id.to_s,
      name:     name.to_s,
      subtitle: subtitle.presence,
      icon:     icon.presence,
      color:    color.presence,
    }.compact
  end

  def lists
    current_user.lists.order(:name).map { |list|
      item(list.id, list.name, subtitle: list.description, icon: list.icon, color: list.icon_color)
    }
  end

  def spells
    scope = current_user.accessible_spells.active.enabled.order(:name)
    scope.reject(&:sigil?).map { |spell|
      icon = spell.monitor.present? ? "dot.radiowaves.left.and.right" : nil
      item(spell.id, spell.name, subtitle: spell.attunement, icon: icon)
    }
  end

  def rituals
    rituals = current_user.rituals.where(enabled: true).order(:position)
    rituals.map { |ritual| item(ritual.id, ritual.name, icon: ritual.hearth_icon) }
  end

  def hearths
    Conversation.accessible_hearths_for(current_user).map { |hearth|
      item(
        hearth.id,
        hearth.display_name,
        subtitle: hearth.familiar_name,
        icon:     hearth.familiar_theme,
      )
    }
  end

  def progress_sources
    InProgress.sources(current_user).map { |source|
      item(source[:id], source[:name], icon: source[:icon])
    }
  end

  def panels
    current_user.app_panels.order(:key).map { |panel|
      title = panel.content["title"].presence || panel.key.titleize
      item(panel.key, title, icon: panel.content["icon"])
    }
  end

  def agendas
    ids = Familiar::Context.agenda_source_map(current_user).keys
    Agenda.where(id: ids).order(:name).map { |agenda|
      item(agenda.id, agenda.name, color: agenda.color)
    }
  end

  def conversations
    threads = current_user.conversations.active.familiar.order(last_message_at: :desc)
    threads.map { |thread|
      item(thread.id, thread.display_name, subtitle: thread.familiar_name, icon: thread.familiar_theme)
    }
  end

  # Home first, then the addresses someone bothered to label: those are the
  # places worth noticing an arrival at.
  def places
    scope = Address.joins(:contact).where(contacts: { user_id: current_user.id })
    scope = scope.where.not(lat: nil).where.not(lng: nil)
    home = scope.where("LOWER(contacts.name) = 'home'")
    labeled = scope.where.not(id: home.select(:id)).where.not(label: [nil, ""]).order(:id)
    (home.to_a + labeled.limit(MAX_PLACES).to_a).first(MAX_PLACES).map { |address|
      home = address.contact.name.to_s.casecmp?("home")
      name = home ? "Home" : (address.label.presence || address.contact.name)
      { id: address.id.to_s, name: name, lat: address.lat, lng: address.lng, radius: PLACE_RADIUS }
    }
  end
end

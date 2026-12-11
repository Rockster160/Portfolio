class Arcana::Runes::Contact < Arcana::Runes::Base
  PERMIT_ATTRS = [:name, :nickname, :username, :permit_relay, :phone, :data].freeze

  def transmute(value)
    case value
    when ::Contact then value
    when ::ActiveRecord::Relation then transmute(value.one? ? value.first : value.to_a)
    else ::SoftAssign.call(::Contact.new, @casting.transmute(value, :Hash))
    end
  end

  # [Contact]
  #   #find(String|Numeric)
  #   #search(String)::Array
  #   #create(content(ContactData))
  #   #contact_relay(String content(...))::Boolean
  #   .name::String
  #   .nickname::String
  #   .username::String
  #   .permitRelay?::Boolean
  #   .phone::String
  #   .data::Hash
  #   .update!(content(ContactData))
  #   .relay(content(...))::Boolean
  #   .get(String)::Any
  #   .set!(String " : " Any)
  # *[ContactData]
  #   #name(String)
  #   #nickname(String)
  #   #username(String)
  #   #permitRelay?(Boolean)
  #   #phone(String)
  #   #data(content(Hash))

  def execute(line)
    method_sym = line.methodname.to_s.underscore.gsub(/[^\w]/, "").to_sym
    case method_sym
    when :id, *PERMIT_ATTRS
      case token_class(line.objname)
      when :Contact
        token_val(line.objname)[method_sym]
      when :ContactData
        send(method_sym, *evalargs(line.args))
      end
    when :tags
      return tag_names(token_val(line.objname)) if token_class(line.objname) == :Contact

      fallback(line)
    else fallback(line)
    end
  end

  def find(name)
    found = @casting.user.contacts.find_by(id: name) if name.match?(/^\d+$/)
    found ||= @casting.user.contacts.name_find(name)
    found
  end

  def search(name)
    @casting.user.contacts.search(name)
  end

  def create(details)
    @casting.user.contacts.create(params(details))
  end

  def update!(contact, details)
    @casting.user.contacts.find(contact[:id]).tap { |c|
      c.update(params(details))
    }
  end

  def get(contact, key)
    @casting.user.contacts.find(contact[:id]).data[key]
  end

  def set!(contact, key, value)
    @casting.user.contacts.find(contact[:id]).tap { |c| c.update(data: c.data.merge({ key => value })) }
  end

  # Relay sends data to a friend's spells, invoking any spells they have
  # attuned to :relay. The friend must have permit_relay enabled on
  # their contact entry for you (bidirectional trust). A `from` key with your
  # username is automatically merged into the data payload.
  #
  # Returns true if the relay was sent, false if the friend wasn't found or
  # relay isn't permitted.
  #
  # Class method - look up contact by name/username/alias:
  #   Contact.relay("Alice", {action: "unlock", code: "1234"})
  #
  # Instance method - relay to an already-resolved contact:
  #   alice = Contact.find("Alice")
  #   alice.relay({action: "unlock", code: "1234"})

  def contact_relay(name, data)
    friend = @casting.user.contacts.name_find(name)&.friend if name.is_a?(::String)
    friend ||= @casting.user.contacts.find_by(id: name[:id])&.friend if name.is_a?(::Hash)

    return false if friend&.contacts&.where(friend_id: @casting.user.id, permit_relay: true).blank?

    ::Arcana.invoke(
      friend, :relay, @casting.transmute(data, :Hash).merge(from: @casting.user.username),
      auth: :invoke, auth_id: @casting.spell&.id,
    )
    true
  end

  def relay(contact, data)
    friend = @casting.user.contacts.find_by(id: contact[:id])&.friend

    return false if friend&.contacts&.where(friend_id: @casting.user.id, permit_relay: true).blank?

    ::Arcana.invoke(
      friend, :relay, @casting.transmute(data, :Hash).merge(from: @casting.user.username),
      auth: :invoke, auth_id: @casting.spell&.id,
    )
    true
  end

  # [ContactData]

  def name(text)
    { name: text }
  end

  def nickname(text)
    { nickname: text }
  end

  def username(text)
    { username: text }
  end

  def permit_relay(bool)
    { permit_relay: bool }
  end

  def phone(text)
    { phone: text }
  end

  def data(details={})
    { data: details }
  end

  private

  def tag_names(contact)
    return [] if contact.nil?

    contact.tags.pluck(:name)
  end

  def params(details)
    @casting.transmute(details, :Hash).slice(*PERMIT_ATTRS).tap { |obj|
      obj[:data] = @casting.transmute(obj[:data], :Hash) if obj.key?(:data)
    }
  end
end

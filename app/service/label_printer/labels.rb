module LabelPrinter
  # What a QR label says, for each kind of thing that has one: the title printed above the code and
  # the address the code opens. These are the same as the QR buttons on the site give.
  module Labels
    module_function

    KINDS = %i[box game spell link address].freeze

    # `{ kind:, id:, title:, url: }`, or a raised sentence saying why not.
    def resolve!(user, kind:, name: nil, title: nil, casts: false)
      label = (
        case kind.to_s.to_sym
        when :box then box(user, name)
        when :game then game(user, name)
        when :spell then spell(user, name, casts: casts)
        when :link then link(user, name)
        when :address then address(name)
        else raise "a label is for a #{KINDS.to_sentence(last_word_connector: " or ")}"
        end
      )
      label[:title] = title.to_s.strip if title.present?
      raise "a label needs a title to print" if label[:title].blank?

      label
    end

    # With no name, the one filed most recently.
    def box(user, name)
      found = (
        if name.present?
          ::Familiar::Inventory.resolve!(user, name, verb: "print a label for", arg: :name)
        else
          ::Box.where(user_id: user.id).order(created_at: :desc).first
        end
      )
      raise "there are no boxes in the inventory yet" if found.nil?

      { kind: :box, id: found.param_key, title: found.name, url: bare(box_url(found)) }
    end

    def game(user, name)
      raise "which game is the label for?" if name.blank?

      library = ::GameTemplate.shared_with(user)
      found = ::GameTemplate.find_by_alias(user, name)
      found ||= only(library.where("name ILIKE ?", like(name)))
      raise "no game called #{name.to_s.strip.inspect}" if found.nil?

      { kind: :game, id: found.id, title: found.name, url: found.short_url }
    end

    # A spell's label opens its page with the cast button, or casts it the moment it's scanned when
    # that's asked for and the spell needs nothing typed in.
    def spell(user, name, casts:)
      raise "which spell is the label for?" if name.blank?

      spells = user.spells.where(archived_at: nil)
      found = ::Scribe.find_spell(user, name) || only(spells.where("name ILIKE ?", like(name)))
      raise "no spell called #{name.to_s.strip.inspect}" if found.nil?
      if casts && found.needs_inputs?
        raise "#{found.name} needs something typed in, so its label has to open the page"
      end

      url = casts ? found.touchstone_url : found.short_url
      { kind: :spell, id: found.id, title: found.name, url: url }
    end

    def link(user, name)
      key = name.to_s.strip.split("/").last
      found = user.short_links.find_by(key: key.to_s.upcase) if key.present?
      raise "no short link #{name.to_s.strip.inspect}" if found.nil?

      { kind: :link, id: found.key, title: URI.parse(found.url).host, url: found.short_url }
    end

    def address(name)
      raise "an address label needs the address" if name.blank?

      { kind: :address, id: nil, title: nil, url: bare(name.to_s.strip) }
    end

    def box_url(box)
      Rails.application.routes.url_helpers.box_url(box, host: "rdjn.me")
    end

    def bare(url)
      url.gsub(%r{\Ahttps?://}, "").gsub(":3141", "")
    end

    def like(name)
      "%#{ActiveRecord::Base.sanitize_sql_like(name.to_s.strip)}%"
    end

    # A partial name counts only when it picks out one thing.
    def only(scope)
      found = scope.limit(2).to_a
      found.first if found.length == 1
    end
  end
end

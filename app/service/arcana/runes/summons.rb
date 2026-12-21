class Arcana::Runes::Summons < Arcana::Runes::Base
  def transmute(value)
    case value
    when ::Summons then value
    when ::ActiveRecord::Relation then transmute(value.one? ? value.first : value.to_a)
    else ::SoftAssign.call(::Summons.new, @casting.transmute(value, :Hash))
    end
  end

  # [Summons]
  #   #find(String|Numeric)
  #   #all("complete?" Boolean(false))::Array
  #   #create("Title" TAB String BR "Data" TAB Hash? BR "Questions" content(SummonsQuestion) "Deliver" BR Boolean)
  #   .update("Title" TAB String BR "Data" TAB Hash? BR "Questions" content(SummonsQuestion))::Boolean
  #   .destroy::Boolean
  #   .deliver::Boolean
  # [SummonsQuestion]
  #   #text(String:"Question Text" BR "Default" String)
  #   #duration(String:"Question Text" BR "Default" String)
  #   #textarea(String:"Question Text" BR "Default" String)
  #   #search(String:"Question Text" BR String:"Search" BR String?:"Title" BR String?:"Detail" BR Boolean?:"Several" Boolean?:"Free text" BR Any?:"Default")
  #   #number(String:"Question Text" BR "Default" Numeric? "Min" Numeric? "Max" Numeric? "Step" Numeric?)
  #   #checkbox(String:"Question Text" BR "Default" Boolean)
  #   #choices(String:"Question Text" content(String))
  #   #select(String:"Question Text" content(String) "Default" String?)
  #   #chips(String:"Question Text" content(String) "Default" String? BR "Colors" Hash? BR Boolean?:"Optional")
  #   #scale(String:"Question Text" BR Numeric?:"Min" Numeric?:"Max" Numeric?:"Default" BR Boolean?:"Only if moved")
  #   #toggles(String:"Question Text" content(String) BR "Colors" Hash? BR "Labels" Hash?)
  #   #date(String:"Question Text" BR "Default" Date?)
  #   #datetime(String:"Question Text" BR "Default" Date?)
  #   #time(String:"Question Text" BR "Default" Date?)
  #   #color(String:"Question Text" BR "Default" String)
  #   #hidden(String:"Key" Any:"Value")
  #   #hint(String)
  #   #beside(SummonsQuestion BR String?:"Shown as")::SummonsQuestion

  def find(id)
    summonses.find_by(id: id)
  end

  def all(include_complete)
    scoped = summonses
    scoped = scoped.unanswered unless include_complete
    scoped
  end

  # A data key that keeps a summons out of the Familiar thread. Everything a thread
  # shows is read back into the companion's context, so a question that should
  # never be part of a conversation stays on /summons.
  APP_ONLY = :app_only

  # Posted into the Familiar thread as a form, which pushes on its own. `deliver`
  # still pushes the /summons link for a summons that stays in the app, or for
  # someone with no thread to put it in.
  def create(title, data, questions, deliver)
    summonses.create(
      question: title,
      params:   ::Tokenizing::InvokeData.serialize(@casting.transmute(data.presence, :Hash).presence),
      options:  Array.wrap(questions).flatten.select { |q| q.is_a?(Hash) },
    ).tap { |summons|
      ::Arcana.invoke(
        @casting.user, :summons, summons.with_arcana_attrs(state: :create),
        auth: :invoke, auth_id: @casting.spell&.id
      )
      posted = ::Familiar::SummonsDelivery.post!(@casting.user, summons) if summons.persisted? && !app_only?(summons)
      # One waiting its turn in a queue is pushed when it's asked.
      broadcast_push(summons) if deliver && posted.nil? && !::Familiar::SummonsQueue.waiting?(summons)
    }
  end

  PERMIT_ATTRS = [:id, :title, :data, :questions, :response].freeze

  def execute(line)
    method_sym = line.methodname.to_s.underscore.gsub(/[^\w]/, "").to_sym
    case method_sym
    when *PERMIT_ATTRS
      summons = token_val(line.objname)
      case method_sym
      when :id        then summons[:id]
      when :title     then summons[:question]
      when :data      then summons[:params]
      when :questions then summons[:options]
      when :response  then summons[:response]
      end
    else fallback(line)
    end
  end

  def update(summons_data, title, data, questions)
    summons = load_summons(summons_data)
    attrs = {}
    attrs[:question] = title if title.present?
    attrs[:params] = ::Tokenizing::InvokeData.serialize(@casting.transmute(data, :Hash)) if data.present?
    attrs[:options] = Array.wrap(questions).flatten.select { |q| q.is_a?(Hash) } if questions.present?
    summons.update(attrs)
  end

  # Asks it again: the form already in the Familiar thread is replaced by a fresh
  # one at the bottom, so a question someone has scrolled past comes back to
  # them without a second copy. False for one already answered, one kept in
  # the app, or someone with no thread to put it in.
  def deliver(summons_data) # rubocop:disable Naming/PredicateMethod -- Arcana method names cannot carry `?`
    summons = load_summons(summons_data)
    return false if app_only?(summons)

    ::Familiar::SummonsDelivery.post!(@casting.user, summons).present?
  end

  # [SummonsQuestion]

  def text(text, default)
    {
      type:     :text,
      question: text,
      default:  default,
    }
  end

  def checkbox(text, default)
    {
      type:     :checkbox,
      question: text,
      default:  default,
    }
  end

  def choices(text, options, selected=[])
    {
      type:     :choices,
      question: text,
      selected: Array(selected),
      choices:  listed(options),
    }
  end

  # `only_if_moved` makes the slider a question that can go unanswered: it
  # waits greyed out at `default` - usually the last answer given - and the
  # response carries it only once it has been touched, even if it's let go
  # exactly where it started.
  def scale(text, min, max, default, only_if_moved=false) # rubocop:disable Style/OptionalBooleanParameter -- Arcana arguments are positional
    question = {
      type:     :scale,
      question: text,
      min:      min,
      max:      max,
      default:  default,
    }
    question[:optional] = true if only_if_moved
    question
  end

  # A row of small buttons that are normally left alone, for reporting that
  # something happened. Answers the same way `choices` does - a list of the
  # pressed ones - so everything that reads a response already reads this.
  #
  # `labels` is what a button shows in place of its choice (choice => label).
  # The choice is still what's answered and logged, so a button can read as
  # anything without changing what it reports.
  def toggles(text, options, colors={}, labels={})
    named = labels.respond_to?(:to_h) ? labels.to_h.transform_keys(&:to_s) : {}
    {
      type:     :choices,
      style:    :toggles,
      question: text,
      selected: [],
      choices:  listed(options),
      colors:   ::SummonsChips.colors(listed(options), colors),
      labels:   named.slice(*listed(options).map(&:to_s)).compact_blank.presence,
    }.compact
  end

  def date(text, default)
    {
      type:     :date,
      question: text,
      default:  format_date(default),
    }
  end

  def datetime(text, default)
    {
      type:     :datetime,
      question: text,
      default:  format_datetime(default),
    }
  end

  def time(text, default)
    {
      type:     :time,
      question: text,
      default:  format_time(default),
    }
  end

  def number(text, default, min, max, step)
    {
      type:     :number,
      question: text,
      default:  default,
      min:      min,
      max:      max,
      step:     step,
    }
  end

  def select(text, options, default)
    {
      type:     :select,
      question: text,
      choices:  listed(options),
      default:  default,
    }
  end

  # A select for a few short options, drawn as tappable chips. `colors` maps a
  # choice to the color it lights up in; see SummonsChips for the ones it knows
  # without being told.
  #
  # `optional` lets it go unanswered: no chip has to be picked, and tapping the
  # picked one again clears it.
  def chips(text, options, default=nil, colors={}, optional=false) # rubocop:disable Style/OptionalBooleanParameter -- Arcana arguments are positional
    {
      type:     :chips,
      question: text,
      choices:  listed(options),
      default:  default,
      colors:   ::SummonsChips.colors(listed(options), colors),
      optional: (true if @casting.transmute(optional, :Boolean)),
    }.compact
  end

  # A minutes value the person may type in whatever shape it comes out of their
  # head — "52", "1:32", "97m", "1h 32". It posts as a plain string and the
  # `Parse Duration` Sigil turns it into minutes on submit; the widget's
  # only job here is to render wide enough to hold "1h 32m" and to be findable
  # by the script that shows what it read back. A `number` input cannot: it
  # silently drops everything that is not a bare integer.
  #
  # `live` is a duration still running - the time since something started. The
  # form already out for it runs the summons's load step again each minute while
  # it waits, so a load that works the value out keeps it current.
  def duration(text, default, live=nil)
    {
      type:     :duration,
      question: text,
      default:  format_duration(default),
      live:     @casting.transmute(live, :Boolean) || nil,
    }.compact
  end

  # A box that searches the person's records as they type, pre-filtered:
  # "action_events:print" searches action events, always for "print", plus
  # whatever is typed. Title and Detail are markdown drawn per result with
  # {field} filled from the record; the title is also what stays in the box.
  # Answers { id, title }, or a list of them with `several`. See SummonsSearch.
  # `default` is what it opens holding: a record, its id, or { id, title }.
  def search(text, query, title=nil, detail=nil, several=false, free_text=false, default=nil) # rubocop:disable Style/OptionalBooleanParameter,Metrics/ParameterLists -- Arcana arguments are positional
    {
      type:      :search,
      question:  text,
      query:     query.to_s,
      title:     title.presence,
      detail:    detail.presence,
      multiple:  (true if @casting.transmute(several, :Boolean)),
      free_text: (true if @casting.transmute(free_text, :Boolean)),
      default:   search_default(default),
    }.compact
  end

  def textarea(text, default)
    {
      type:     :textarea,
      question: text,
      default:  default,
    }
  end

  def color(text, default)
    {
      type:     :color,
      question: text,
      default:  default.presence || "#000000",
    }
  end

  def hidden(key, value)
    {
      type:     :hidden,
      question: key,
      default:  value,
    }
  end

  # Small print under the question before it — what a default was based on, so
  # it can be checked rather than trusted. No input, so it posts nothing.
  def hint(text)
    {
      type:     :hint,
      question: text,
    }
  end

  # The same question, drawn on the line of the one before it. A question's
  # text is the key its answer is saved under, so it has to be unique; `label`
  # lets several share the same words on screen.
  def beside(question, label)
    @casting.transmute(question, :Hash).symbolize_keys.merge(inline: true, label: label.presence).compact
  end

  private

  def search_default(value)
    case value
    when nil, "" then nil
    when ::ActiveRecord::Base then { id: value.id, title: value.try(:name).to_s }
    when ::Hash then value.to_h.symbolize_keys.slice(:id, :title).presence
    else { id: value, title: "" }
    end
  end

  # The choices a question offers. A list built ahead of time arrives inside a
  # content block as one entry of its own, so it is opened back out.
  def listed(options)
    Array(options).flatten
  end

  def format_date(value)
    return value if value.is_a?(String)
    return nil if value.blank?

    value.to_date.strftime("%Y-%m-%d")
  end

  def format_datetime(value)
    return value if value.is_a?(String)
    return nil if value.blank?

    value.in_time_zone(@casting.user.timezone).strftime("%Y-%m-%dT%H:%M")
  end

  # A stored duration arrives as a number of minutes (the workout ping writes
  # one, spell 232 computes one). Blank has to stay blank — `to_s` on nil would
  # put "" through fine, but an Integer 0 must not become "0" and read as an
  # answer nobody gave.
  def format_duration(value)
    return value if value.is_a?(String)
    return nil if value.blank?

    value.to_s
  end

  def format_time(value)
    return value if value.is_a?(String)
    return nil if value.blank?

    value.in_time_zone(@casting.user.timezone).strftime("%H:%M")
  end

  def broadcast_push(summons)
    return unless Rails.env.production?

    WebPushNotifications.send_to(@casting.user, {
      title: summons.question,
      tag:   summons.params&.symbolize_keys&.[](:tag),
      url:   Rails.application.routes.url_helpers.summons_url(summons),
      badge: @casting.user.summonses.unanswered.reload.count,
      data:  ::AppDevices::NotificationActions.for_summons(summons).presence,
    }.compact)
  end

  def app_only?(summons)
    ::ActiveModel::Type::Boolean.new.cast(summons.params.to_h.with_indifferent_access[APP_ONLY])
  end

  def load_summons(summons)
    return summons if summons.is_a?(::Summons)

    @casting.user.summonses.find(transmute(summons)[:id])
  end

  def summonses
    @summonses ||= @casting.user.summonses.order(created_at: :desc).page(1).per(50)
  end
end

class Arcana::Runes::Vow < Arcana::Runes::Base
  PERMIT_ATTRS = [:name, :execute_at, :invoke, :data].freeze
  def transmute(value)
    case value
    when ::Vow then value
    when ::ActiveRecord::Relation then transmute(value.one? ? value.first : value.to_a)
    else ::SoftAssign.call(::Vow.new, @casting.transmute(value, :Hash))
    end
  end

  # [Vow]
  #   #find(String|Numeric)
  #   #search # Using attunement syntax scope:word::data
  #   #releaseByTag(String String)::Boolean
  #   .update!(content(VowData))
  #   .release!::Boolean
  #   .id::String # String or Numeric?
  #   .executeAt::Date
  #   .invoke::String
  #   .data::Hash
  # *[VowData]
  #   #executeAt(Date)
  #   #invoke(String)
  #   #data(content(Hash))

  def execute(line)
    method_sym = line.methodname.to_s.underscore.gsub(/[^\w]/, "").to_sym
    case method_sym
    when :id, *PERMIT_ATTRS
      case token_class(line.objname)
      when :Vow
        token_val(line.objname)[method_sym]
      when :VowData
        send(method_sym, *evalargs(line.args))
      end
    else fallback(line)
    end
  end

  # [Vow]

  def find(id)
    pending_vows.find_by(id: id)
  end

  def search(q, limit, order)
    limit = (limit.presence || 50).to_i.clamp(1..100)
    order = [:asc, :desc].include?(order.to_s.downcase.to_sym) ? order.to_s.downcase.to_sym : :desc
    results = pending_vows.break_searcher(q).sort_by(&:execute_at)
    results.reverse! if order == :desc
    results.first(limit)
  end

  def create(details)
    fix_params = params(details).compact_blank.reverse_merge(execute_at: ::Time.current)
    record = @casting.user.vows.create!(fix_params)
    ::Arcana::Vows.update(record) # Schedules the job
    ::Arcana::Vows.broadcast(record, :created)
    record
  end

  def update!(vow, details)
    pending_vows.find_by(id: vow[:id])&.tap { |record|
      record.update(params(details))
      ::Arcana::Vows.update(record)
      ::Arcana::Vows.broadcast(record, :updated)
    } || false
  end

  def release!(vow)
    pending_vows.find_by(id: vow[:id])&.then { |record|
      ::Arcana::Vows.release(record)
      record.destroy
      ::Arcana::Vows.broadcast(record, :released)
      true
    } || false
  end

  def releaseByTag(scope, tag) # rubocop:disable Naming/MethodName,Naming/PredicateMethod
    tagged = pending_vows.where(invoke: scope)
    matched = tagged.select { |record| record.data&.dig("tag") == tag }
    matched.each { |record|
      ::Arcana::Vows.release(record)
      record.destroy
      ::Arcana::Vows.broadcast(record, :released)
    }
    matched.any?
  end

  # [VowData]

  def execute_at(date)
    return if date.nil? || date.year <= 0 # Invalid date should just leave blank

    { execute_at: date }
  end

  def name(text)
    { name: text }
  end

  def invoke(text)
    { invoke: text }
  end

  def data(details={})
    { data: details }
  end

  private

  def pending_vows
    @casting.user.vows.not_started
  end

  def params(details)
    @casting.transmute(details, :Hash).slice(*PERMIT_ATTRS).tap { |obj|
      obj[:data] = @casting.transmute(obj[:data], :Hash) if obj.key?(:data)
    }
  end
end

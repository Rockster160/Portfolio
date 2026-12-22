class Arcana::Runes::Box < Arcana::Runes::Base
  # Read off a box; `id` is its handle, the code on its QR label.
  PERMIT_ATTRS = [:id, :name, :notes, :description].freeze

  def transmute(value)
    case value
    when ::Box then value
    when ::ActiveRecord::Relation then transmute(value.first)
    when ::Hash then find(value.with_indifferent_access[:id])
    when ::String, ::Symbol then find(value)
    end
  end

  # [Box]
  #   #find(String)::Box
  #   #search(String)::Array
  #   #newest::Box
  #   #create("Name" String BR "Inside" Box? BR "Quick notes" String? BR "Description" String?)::Box
  #   .id::String
  #   .name::String
  #   .notes::String
  #   .description::String
  #   .location::String
  #   .parent::Box
  #   .topLevel::Boolean
  #   .contents::Array

  def execute(line)
    method_sym = line.methodname.to_s.underscore.gsub(/[^\w]/, "").to_sym
    return fallback(line) unless line.objname.match?(/^[a-z_]/) && method_sym.in?(PERMIT_ATTRS)

    box = transmute(token_val(line.objname))
    method_sym == :id ? box&.param_key : box&.public_send(method_sym)
  end

  # By handle first, the way a scanned label names it, then by name, one of
  # their own before one shared with them.
  def find(key)
    return if key.blank?

    [boxes, @casting.user.inventory_boxes].each { |scope|
      found = scope.find_by(param_key: key.to_s.upcase)
      found ||= scope.where("name ILIKE ?", key.to_s).order(created_at: :desc).first
      return found if found
    }
    nil
  end

  def search(query)
    ::InventorySearch.call(user: @casting.user, query: query.to_s).boxes
  end

  # The box of theirs filed most recently, wherever it went.
  def newest
    boxes.order(created_at: :desc).first
  end

  def create(name, inside=nil, notes=nil, description=nil)
    parent = transmute(inside)
    ::Familiar::Inventory.file!(
      @casting.user,
      parent,
      name:        name.to_s.squish,
      notes:       notes.to_s.strip.presence,
      description: description.to_s.strip.presence,
    )
  end

  # Where it is, "Garage > Shelf 2", without its own name.
  def location(box)
    ::Familiar::Inventory.location_of(transmute(box)).to_s
  end

  # What it's in, or nothing for a box at the top level.
  def parent(box)
    transmute(box)&.parent
  end

  def topLevel(box) # rubocop:disable Naming/MethodName,Naming/PredicateMethod -- Arcana method names cannot carry `?`
    found = transmute(box)
    found.present? && found.parent_key.nil?
  end

  def contents(box)
    transmute(box)&.contents_for(@casting.user).to_a
  end

  private

  def boxes
    ::Box.where(user_id: @casting.user.id)
  end
end

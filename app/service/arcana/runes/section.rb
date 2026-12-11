class Arcana::Runes::Section < Arcana::Runes::Base
  PERMIT_ATTRS = [:name, :color].freeze

  def transmute(value)
    case value
    when ::Section then value
    when ::ActiveRecord::Relation then transmute(value.one? ? value.first : value.to_a)
    else ::SoftAssign.call(::Section.new, @casting.transmute(value, :Hash))
    end
  end

  # [Section]
  #   #find(String:List String:Section)
  #   #create(String:List String:Name String:Color)
  #   .id::Numeric
  #   .name::String
  #   .color::String
  #   .update!(String?:Name String?:Color)::Boolean
  #   .destroy::Boolean

  def find(list_name, section_name)
    list = List.by_name_for_user(list_name, @casting.user)
    list&.sections&.where_soft_name(section_name)&.take
  end

  def create(list_name, name, color)
    list = List.by_name_for_user(list_name, @casting.user)
    list.sections.create!(name: name, color: color).tap { |section|
      ::Arcana.invoke(
        @casting.user, :section, section.with_arcana_attrs(action: :added),
        auth: :invoke, auth_id: @casting.spell&.id
      )
    }
  end

  def execute(line)
    method_sym = line.methodname.to_s.underscore.gsub(/[^\w]/, "").to_sym
    case method_sym
    when :id, *PERMIT_ATTRS
      token_val(line.objname)[method_sym]
    else fallback(line)
    end
  end

  def update!(section_data, new_name, new_color)
    section = load_section(section_data)
    attrs = {}
    attrs[:name] = new_name if new_name.present?
    attrs[:color] = new_color if new_color.present?
    section.update!(attrs) if attrs.present?
    ::Arcana.invoke(
      @casting.user, :section, section.with_arcana_attrs(action: :changed),
      auth: :invoke, auth_id: @casting.spell&.id
    )
    section
  end

  def destroy(section_data)
    section = load_section(section_data)
    section.list_items.update_all(section_id: nil)
    section.destroy.tap {
      ::Arcana.invoke(
        @casting.user, :section, section.with_arcana_attrs(action: :removed),
        auth: :invoke, auth_id: @casting.spell&.id
      )
    }
  end

  private

  def load_section(arcana_section)
    return arcana_section if arcana_section.is_a?(::Section)

    @casting.user.lists.joins(:sections).merge(::Section.where(id: transmute(arcana_section)[:id])).first&.sections&.find(transmute(arcana_section)[:id])
  end
end

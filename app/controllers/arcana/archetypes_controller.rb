# A person's archetypes and standalone enchantments: the list, an archetype's
# page, the builder for one of its enchantments, and the definition saved as
# it's edited.
class Arcana::ArchetypesController < ApplicationController
  before_action :authorize_user
  before_action :set_archetype, except: [:index, :create, :paste]
  helper_method :ench_senders

  def index
    @archetypes = current_user.archetypes.includes(:instances).order(:name)
  end

  def show
    load_page
  end

  def enchantment
    load_page
    @enchantment = @spec.enchantment(params[:enchantment])
    raise ::ActiveRecord::RecordNotFound if @enchantment.nil?

    name = @enchantment["name"]
    @diagram = ::Archetypes::Diagram.new(@spec, name)
    current = @view && @view[:enchantments].find { |item| item[:name] == name }
    @form_name = params[:form].presence_in(@enchantment["forms"].pluck("name"))
    @form_name ||= current&.dig(:form)
    @form_name ||= @spec.start_form(name)
  end

  # Only a name and which kind: everything else is added on the page this
  # opens - an archetype's enchantments and traits, an enchantment's forms.
  def create
    kind = params[:kind].to_s == "enchantment" ? :enchantment : :standard
    definition = kind == :enchantment ? { enchantments: [{ forms: [] }] } : {}
    @archetype = current_user.archetypes.new(
      name:       params[:name].to_s.strip,
      kind:       kind,
      definition: definition,
    )
    if !@archetype.save
      redirect_to arcana_archetypes_path, alert: @archetype.errors.map(&:message).to_sentence
    elsif kind == :enchantment
      redirect_to enchantment_arcana_archetype_path(
        @archetype,
        enchantment: ::Enchantments::Definition::STANDALONE,
      )
    else
      redirect_to arcana_archetype_path(@archetype)
    end
  end

  # Copy as Arcana read back in: an archetype of that name is replaced,
  # otherwise one is made.
  def paste
    read = ::Archetypes::PasteText.call(params[:text])
    archetype = ::Archetype.named(current_user, read.name)
    archetype ||= current_user.archetypes.new(name: read.name)
    if archetype.update(kind: read.kind, definition: read.definition)
      redirect_to arcana_archetype_path(archetype)
    else
      redirect_to arcana_archetypes_path, alert: archetype.errors.map(&:message).uniq.to_sentence
    end
  rescue ::Archetypes::PasteText::Invalid => e
    redirect_to arcana_archetypes_path, alert: e.message
  end

  # The editor sends the whole definition on every change. A rename or a
  # removal also says what it was, so whatever reads that name follows it.
  def update
    definition = edited(params.require(:definition).permit!.to_h)
    if params[:rename].present? || params[:prune].present?
      @archetype.edit_instances { |extension| edited(extension) }
    end

    if @archetype.update(definition: definition)
      render json: { definition: @archetype.definition }
    else
      render json: { errors: @archetype.errors.map(&:message).uniq }, status: :unprocessable_entity
    end
  end

  def destroy
    @archetype.instances.each { |object| ::Enchantments::Engine.new(object).destroy! }
    @archetype.destroy!
    redirect_to arcana_archetypes_path
  end

  private

  # A definition with the rename or removal this save carries applied to it.
  def edited(definition)
    if (rename = params[:rename]).present?
      definition = ::Archetypes::Rename.call(
        definition,
        kind: rename[:kind],
        from: rename[:from],
        to:   rename[:to],
      )
    end
    if (prune = params[:prune]).present?
      definition = ::Archetypes::Prune.call(definition, kind: prune[:kind], name: prune[:name])
    end
    definition
  end

  # Spells whose code sends this shift, by its own method or through `shift!`.
  def ench_senders(shift)
    @senders ||= {}
    @senders[shift] ||= current_user.spells.active.where(
      "code LIKE :own OR code LIKE :named",
      own:   "%.#{Spell.sanitize_sql_like(shift)}!(%",
      named: "%.shift!(\"#{Spell.sanitize_sql_like(shift)}\")%",
    ).order(:name).to_a
  end

  def set_archetype
    @archetype = current_user.archetypes.find(params[:id])
  end

  def load_page
    @spec = @archetype.spec
    @objects = @archetype.instances.order(:name).to_a
    @object = @objects.find { |object| object.name.casecmp?(params[:instance].to_s) }
    @object ||= @objects.first
    @view = @object && ::Enchantments::Engine.new(@object).view
    @target = @object&.name || @archetype.name
    @attunements = ::Archetypes::Attunements.new(current_user, @archetype)
    @sigils = current_user.spells.active.sigils.order(:name).to_a
    @timer = @spec.timer(params[:timer]) if params[:timer].present?
  end
end

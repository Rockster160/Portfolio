# A person's Jil classes and standalone machines: the list, a class's page,
# the builder for one of its machines, and the definition saved as it's edited.
class Jil::ClassesController < ApplicationController
  before_action :authorize_user
  before_action :set_class, except: [:index, :create, :paste]
  helper_method :sm_senders

  def index
    @classes = current_user.jil_classes.includes(:jil_objects).order(:name)
  end

  def show
    load_page
  end

  def machine
    load_page
    @machine = @spec.machine(params[:machine])
    raise ::ActiveRecord::RecordNotFound if @machine.nil?

    @diagram = ::JilClasses::Diagram.new(@spec, @machine["name"])
    current = @view && @view[:machines].find { |item| item[:name] == @machine["name"] }
    @state = params[:state].presence_in(@machine["states"].pluck("name"))
    @state ||= current&.dig(:state)
    @state ||= @spec.start_state(@machine["name"])
  end

  # Only a name and which kind: everything else is added on the page this
  # opens - a class's machines and values, a machine's states.
  def create
    kind = params[:kind].to_s == "machine" ? :machine : :standard
    definition = kind == :machine ? { machines: [{ states: [] }] } : {}
    @klass = current_user.jil_classes.new(
      name: params[:name].to_s.strip, kind: kind,
      definition: definition
    )
    if !@klass.save
      redirect_to jil_classes_path, alert: @klass.errors.map(&:message).to_sentence
    elsif kind == :machine
      redirect_to machine_jil_class_path(@klass, machine: ::StateMachines::Definition::STANDALONE)
    else
      redirect_to jil_class_path(@klass)
    end
  end

  # Copy as Jil read back in: a class of that name is replaced, otherwise one
  # is made.
  def paste
    read = ::JilClasses::PasteText.call(params[:text])
    klass = ::JilClass.named(
      current_user,
      read.name,
    ) || current_user.jil_classes.new(name: read.name)
    if klass.update(kind: read.kind, definition: read.definition)
      redirect_to jil_class_path(klass)
    else
      redirect_to jil_classes_path, alert: klass.errors.map(&:message).uniq.to_sentence
    end
  rescue ::JilClasses::PasteText::Invalid => e
    redirect_to jil_classes_path, alert: e.message
  end

  # The editor sends the whole definition on every change. A rename or a
  # removal also says what it was, so whatever reads that name follows it.
  def update
    definition = edited(params.require(:definition).permit!.to_h)
    @klass.edit_instances { |extension| edited(extension) } if params[:rename].present? || params[:prune].present?

    if @klass.update(definition: definition)
      render json: { definition: @klass.definition }
    else
      render json: { errors: @klass.errors.map(&:message).uniq }, status: :unprocessable_entity
    end
  end

  def destroy
    @klass.jil_objects.each { |object| ::StateMachines::Engine.new(object).destroy! }
    @klass.destroy!
    redirect_to jil_classes_path
  end

  private

  # A definition with the rename or removal this save carries applied to it.
  def edited(definition)
    if (rename = params[:rename]).present?
      definition = ::JilClasses::Rename.call(
        definition,
        kind: rename[:kind],
        from: rename[:from],
        to:   rename[:to],
      )
    end
    if (prune = params[:prune]).present?
      definition = ::JilClasses::Prune.call(definition, kind: prune[:kind], name: prune[:name])
    end
    definition
  end

  # Tasks whose code sends this event, by its own method or through `fire!`.
  def sm_senders(event)
    @senders ||= {}
    @senders[event] ||= current_user.tasks.active.where(
      "code LIKE :own OR code LIKE :fired",
      own:   "%.#{Task.sanitize_sql_like(event)}!(%",
      fired: "%.fire!(\"#{Task.sanitize_sql_like(event)}\")%",
    ).order(:name).to_a
  end

  def set_class
    @klass = current_user.jil_classes.find(params[:id])
  end

  def load_page
    @spec = @klass.spec
    @objects = @klass.jil_objects.order(:name).to_a
    @object = @objects.find { |object| object.name.casecmp?(params[:instance].to_s) }
    @object ||= @objects.first
    @view = @object && ::StateMachines::Engine.new(@object).view
    @target = @object&.name || @klass.name
    @listeners = ::JilClasses::Listeners.new(current_user, @klass)
    @functions = current_user.tasks.active.functions.order(:name).to_a
    @timer = @spec.timer(params[:timer]) if params[:timer].present?
  end
end

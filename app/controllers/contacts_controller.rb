class ContactsController < ApplicationController
  # The apps open these in a browser that may not be signed in. A guest account there would show
  # none of the person's contacts, so it asks them to sign in instead.
  before_action :store_and_login, only: [:index, :new, :edit], if: -> { current_user.nil? }
  before_action :authorize_user_or_guest, :set_contact
  before_action :authorize_owner, only: [:edit, :update, :destroy]

  def index
    @contacts = current_user.contacts.order("LOWER(name)")
  end

  # JSON lookup used by the agenda details modal to resolve a contact-name
  # location into a street address. Returns `{}` when no contact matches or
  # the contact has no address on file.
  def lookup
    name = params[:name].to_s
    contact = current_user.contacts.name_find(name) if name.present?
    address = contact&.primary_address&.street
    payload = address.present? ? { name: contact.name, address: address } : {}
    render json: payload
  end

  # Every contact's name and email, for finding someone on the calendar pages without asking the
  # server as they type.
  def names
    contacts = current_user.contacts.order(Arel.sql("LOWER(name)")).pluck(:id, :name, :last_name, :email)
    render json: contacts.map { |id, name, last_name, email|
      { id: id, name: [name, last_name].compact_blank.join(" "), email: email }
    }.select { |contact| contact[:name].present? }
  end

  def show
  end

  def new
    @contact = current_user.contacts.new

    render :form
  end

  def edit
    render :form
  end

  def create
    @contact = current_user.contacts.new(contact_params)

    if @contact.save
      redirect_to [:edit, @contact]
    else
      render :form
    end
  end

  def update
    if @contact.update(contact_params)
      redirect_to [:edit, @contact]
    else
      render :form
    end
  end

  def destroy
    if @contact.destroy
      redirect_to contacts_path
    else
      redirect_to @contact,
        alert: "Failed to delete contact: #{@contact.errors.full_messages.join("\n")}"
    end
  end

  private

  def authorize_owner
    return if @contact.user == current_user

    redirect_to contacts_path, alert: "You cannot make changes to this contact."
  end

  def set_contact
    @contact = Contact.find(params[:id]) if params[:id].present?
  end

  def contact_params
    params.require(:contact).permit(
      :name,
      :last_name,
      :maiden_name,
      :nickname,
      :username,
      :phone,
      :email,
      :birth_month,
      :birth_day,
      :birth_year,
      :notes,
      :tag_strings,
      :permit_relay,
    )
  end
end

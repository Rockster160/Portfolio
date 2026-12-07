class ListsController < ApplicationController
  include HomeScreenInstall

  # How many moved lists one sync renders. More than that waits for the next
  # sync, or for the list to be opened.
  SYNC_PAGES = 20

  skip_before_action :verify_authenticity_token
  before_action :authorize_user_or_guest, :color_scheme, except: [:manifest, :icon]
  before_action :set_list, only: [:edit, :update, :show, :destroy, :users, :modify_from_message]
  before_action :set_installed_list, only: [:manifest, :icon]

  def index
    @lists = current_user.ordered_lists
    @sharing = sharing_for(@lists)

    respond_to do |format|
      format.js { render json: @lists.serialize }
      format.html {
        next render(partial: "lists/index", locals: { lists: @lists, sharing: @sharing }) if shell?
      }
    end
  end

  def show
    raise ActionController::RoutingError, "Not Found" if @list.blank?

    @tasks = current_user.accessible_tasks.find(params[:t].split(/[,|]/) || []) if params[:t].present?

    respond_to do |format|
      format.js { render json: @list.serialize }
      format.html {
        next render(partial: "lists/list", locals: { list: @list }) if shell?
      }
    end
  end

  # Changes made on a list page or in the Lists app, in the order they were
  # made. Each is answered on its own, so one that no longer applies (its list
  # or item is gone) is dropped by the device without holding up the rest.
  def changes
    entries = Array(params[:changes]).map { |change|
      change.respond_to?(:permit!) ? change.permit!.to_h : change.to_h
    }
    render json: { results: ListChanges.apply_all!(current_user, entries) }
  end

  # `held` maps each list a device keeps a copy of to the version it holds.
  # The answer is every list's summary, and the page for each held list that
  # has moved since, plus any in `want` the device has no copy of yet, so
  # switching to one of them is already current.
  def sync
    summaries = ListSummaries.for(current_user, base_url: request.base_url)
    held = params[:held].respond_to?(:to_unsafe_h) ? params[:held].to_unsafe_h : {}
    wanted = Array(params[:want]).map(&:to_i)
    moved = summaries.select { |summary|
      version = held[summary[:id].to_s]
      version.nil? ? wanted.include?(summary[:id]) : version.to_i != summary[:version]
    }
    moved_ids = moved.first(SYNC_PAGES).pluck(:id)

    pages = current_user.lists.where(id: moved_ids).to_h { |list|
      [
        list.id,
        {
          version: list.version.to_i,
          title:   list.name,
          html:    render_to_string(partial: "lists/list", locals: { list: list }, formats: [:html]),
        },
      ]
    }
    render json: { lists: summaries, pages: pages }
  end

  # The lists on the Lists app's long-press menu, in order. Every Lists app
  # signed in as this person is told at once, so the menu changes without the
  # app being opened.
  def menu
    ids = Array(params[:list_ids]).map(&:to_i).uniq.first(ListSummaries::MENU_SIZE)
    memberships = current_user.user_lists
    UserList.transaction {
      memberships.where.not(menu_position: nil).update_all(menu_position: nil)
      ids.each_with_index do |list_id, position|
        memberships.where(list_id: list_id).update_all(menu_position: position)
      end
    }
    nudge_lists_devices

    menu = memberships.where.not(menu_position: nil).order(:menu_position).pluck(:list_id)
    render json: { menu: menu }
  end

  # Whether the Lists app's widgets show how many items are left on one list.
  # It's the person's own choice, so it goes on their membership, not the list.
  def counts
    membership = current_user.user_lists.find_by!(list_id: params[:list_id])
    show = ActiveModel::Type::Boolean.new.cast(params[:show]) || false
    membership.update_columns(show_count: show) # rubocop:disable Rails/SkipsModelValidations
    nudge_lists_devices

    render json: { list_id: membership.list_id, show: membership.show_count }
  end

  # The list's own install manifest, so one added to a home screen opens on
  # itself (keeping the view it was installed from), named after itself,
  # wearing the icon picked on its edit page. The install token is `key`,
  # since `t` already picks the list's tasks.
  def manifest
    render_install_manifest(
      @list,
      id:          "list-#{@list.id}",
      path:        list_path(@list),
      query:       params.permit(:mode, :reset, :t, :clear).to_h.compact,
      icon_src:    helpers.home_screen_icon_url(@list),
      description: @list.description.presence || "List: #{@list.name}",
    )
  end

  def icon
    send_home_screen_icon(@list)
  end

  def new
    @list = List.new
  end

  def reorder
    params[:list_ids].each_with_index do |list_id, idx|
      current_user.user_lists.find_by(list_id: list_id).update(
        sort_order:       idx,
        do_not_broadcast: true,
      )
    end

    redirect_to lists_path
  end

  def create
    @list = List.create(list_params)

    if @list.persisted?
      current_user.user_lists.create(
        list_id: @list.id, is_owner: true,
        default: params[:default] == "true"
      )
      trigger(:added, @list)
      redirect_to @list
    else
      render :new
    end
  end

  def update
    if params[:get]
      @list.broadcast!(changed: false)
      trigger(:changed, @list)
      return head :ok
    end
    if params[:sort]
      @list.sort_items!(params[:sort], params[:order])
      trigger(:changed, @list)
      return head :ok
    end

    if @list.update(list_params)
      @user_list&.update(default: params[:default] == "true") if params[:default].present?
      trigger(:changed, @list)
      respond_to do |format|
        format.js { render json: @list.serialize }
        format.html { redirect_to list_path(@list) }
      end
    else
      respond_to do |format|
        format.js { render json: { errors: @list.errors.full_messages }, status: :forbidden }
        format.html { render :edit }
      end
    end
  end

  def destroy
    if @list.owned_by_user?(current_user) && @list.destroy
      trigger(:removed, @list)
      redirect_to lists_path
    else
      redirect_to edit_list_path(@list)
    end
  end

  def receive_update
    @list = List.find(params[:id])

    reorder_list
    @list.broadcast!(changed: params[:ordered].present?)
  end

  private

  # The Lists app on each of the person's devices takes its settings again.
  def nudge_lists_devices
    current_user.app_devices.active.where(app: :lists).find_each do |device|
      device.nudge!(settings: true)
    end
  end

  # A lists page asking for one list or the index without the layout around
  # it, to draw in place of the one on screen.
  def shell?
    params[:shell].present?
  end

  # A list only counts as shared while someone else is on it too. Whoever owns it
  # shared it; anyone else on it was given it.
  def sharing_for(lists)
    memberships = UserList.where(list_id: lists.map(&:id)).group_by(&:list_id)
    memberships.filter_map { |list_id, rows|
      next unless rows.many?

      mine = rows.find { |row| row.user_id == current_user.id }
      [list_id, mine&.is_owner? ? :shared : :shared_with_you]
    }.to_h
  end

  def trigger(action, list)
    # added | changed | removed
    return if list.blank?

    jil_trigger(:list, list.with_jil_attrs(action: action))
  end

  def reorder_list
    # ordered = [
    #   {type: :section, id: 1, items: [
    #     {type: :item, id: 321},
    #     {type: :item, id: 223},
    #     {type: :item, id: 12},
    #   ]},
    #   {type: :item, id: 123},
    #   {type: :item, id: 124},
    #   {type: :section, id: 2, items: [
    #     {type: :item, id: 18},
    #     {type: :item, id: 20},
    #     {type: :item, id: 89},
    #   ]},
    #   {type: :item, id: 126},
    # ]
    objects = params[:ordered].presence&.map { |h| h.permit!.to_unsafe_h } || []

    counter = -1
    objects.reverse.each do |obj_data|
      object = (
        if obj_data[:type].to_sym == :section
          @list.sections.find_by(id: obj_data[:id])
        elsif obj_data[:type].to_sym == :item
          @list.list_items.with_deleted.find_by(id: obj_data[:id])
        end
      )
      next if object.blank?

      object.section_id = nil if obj_data[:type].to_sym == :item
      object.update(sort_order: counter += 1, do_not_broadcast: true)

      next unless obj_data[:type].to_sym == :section

      (obj_data[:items] || []).reverse.each do |item_data|
        item = @list.list_items.with_deleted.find_by(id: item_data[:id])
        next if item.blank?

        item.section_id = obj_data[:id]
        item.update(sort_order: counter += 1, do_not_broadcast: true)
      end
    end
  end

  def set_list
    @list = current_user.lists.find_by(id: params[:id]) || current_user.lists.by_param(params[:id]).take
    @user_list = current_user.user_lists.find_by(list: @list)

    return if @list.present?

    restricted_list = List.find_by(id: params[:id])
    if restricted_list
      @restricted_title = restricted_list.name
      @restricted_description = restricted_list.description.presence || "Organize and track items in real time."
      return render "application/restricted"
    end

    return store_and_login if guest_account?

    redirect_to lists_path, alert: "You do not have permission to view this list."
  end

  def color_scheme
    session[:color_scheme] = params[:style] if params[:style].present?
  end

  def set_installed_list
    @list = find_installed(List, token: params[:key])
    head(:not_found) if @list.nil?
  end

  def list_params
    if params[:list].present?
      params.require(:list).permit(
        :name, :description, :important, :show_deleted, :default,
        :message, :add, :remove, :icon, :icon_color, :icon_data_url
      ).tap { |whitelist|
        whitelist[:add] ||= params[:add] if params[:add].present?
        whitelist[:remove] ||= params[:remove] if params[:remove].present?
        whitelist[:message] ||= params[:message] if params[:message].present?
      }
    else
      params.permit(:message, :add, :remove)
      # params[:message].present? ? { message: params[:message] } : {}
    end
  end
end

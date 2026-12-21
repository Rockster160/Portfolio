class SummonsController < ApplicationController
  before_action :authorize_user_or_guest
  before_action :set_summons, except: [:index, :search]

  def index
    @summonses = current_user.summonses.unanswered.order(created_at: :desc)
    redirect_to @summonses.first if @summonses.one?
  end

  def show
    # Resolve any gid references in params and invoke summons:load
    resolved_params = ::Tokenizing::InvokeData.parse(@summons.params || {}, as: current_user)
    invoke_scope(:summons, @summons.with_arcana_attrs(state: :load, data: resolved_params))
    @summons.reload
  end

  # The settings come along with every request rather than from a saved
  # summons: the same box is drawn in a familiar thread from a form descriptor, and whatever
  # it asks for is searched only among the person's own records anyway.
  def search
    searcher = (SummonsSearch.signed_user(params[:as], params[:query]) if params[:as].present?) || current_user
    finder = SummonsSearch.new(searcher, params.permit(:query, :title, :detail).to_h)
    render json: { results: finder.results(params[:term]) }
  end

  def update
    data = params.dig(:summons, :response)&.permit!.to_h
    data = with_search_answers(data) if data
    @summons.update(response: data)
    invoke_scope(:summons, @summons.with_arcana_attrs(status: :complete))

    remaining = current_user.summonses.unanswered.where.not(id: @summons.id).order(created_at: :desc)
    if remaining.none?
      redirect_to speak_path
    elsif remaining.one?
      redirect_to remaining.first
    else
      redirect_to summons_index_path
    end
  end

  def destroy
    @summons.destroy
    invoke_scope(:summons, @summons.with_arcana_attrs(status: :skip))
    redirect_to summons_index_path
  end

  private

  # A Search answer posts as `{ id, title }`, or a list of them. Each is read
  # through SummonsSearch, so the saved title is the record's own and an id the
  # question would never have offered is not kept.
  def with_search_answers(data)
    Array.wrap(@summons.options).each { |option|
      option = option.to_h.symbolize_keys
      next unless option[:type].to_s == "search"

      question = option[:question].to_s
      next unless data.key?(question)

      data[question] = (
        begin
          SummonsSearch.new(current_user, option).answer(data[question])
        rescue SummonsSearch::Invalid
          nil
        end
      )
    }
    data
  end

  def set_summons
    @summons = current_user.summonses.find_by(id: params[:id])

    return if @summons.present?
    return store_and_login if guest_account?

    redirect_to summons_index_path, alert: "You do not have permission to view this summons."
  end
end

# A spell's touchstone, a cast-on-scan link, /r/KEY: opening it is the press.
#
# The GET only renders. The run is a POST the page's own script sends once the
# page is actually on screen, so anything that fetches the link without a
# person looking at it (link previews, crawlers, prefetch, a prerender, a
# background tab) gets a page and nothing runs.
#
# Every GET hands the page a single-use pass, and the page swaps its URL for
# one carrying that pass before it runs. A reload, or a tab the browser
# restores later, lands on the pass URL, and that URL never runs by itself:
# only a fresh open of /r/KEY does.
class Arcana::TouchstonesController < ApplicationController
  PASS_TTL = 10.minutes

  before_action :authorize_user
  before_action :set_spell
  before_action { no_store }

  def show
    response.headers["X-Robots-Tag"] = "noindex, nofollow"
    return head(:no_content) if prefetch?

    @state = (
      if @spell.needs_inputs?
        :inputs
      elsif params[:once].present?
        spent?(params[:once]) ? :ran : :idle
      else
        :run
      end
    )
    @pass = issue_pass if @state == :run

    render layout: false
  end

  def create
    return head(:unprocessable_entity) if @spell.needs_inputs?

    nonce = pass_nonce(params[:once])
    return head(:gone) if nonce.nil?
    return head(:conflict) unless spend!(nonce)

    ::Arcana::Casting.async_call(
      @spell.user, @spell.code, { execute: true }, spell: @spell, auth: :cast, auth_id: current_user.id
    )
    head :ok
  end

  private

  def set_spell
    @spell = current_user.accessible_spells.from_key(params[:id])
  end

  # Chrome, Firefox and Safari all mark speculative loads. Answering them with
  # nothing keeps them from being kept and shown later as if it were a visit.
  def prefetch?
    purpose = [request.headers["Sec-Purpose"], request.headers["Purpose"], request.headers["X-Moz"]]
    purpose.compact.any? { |value| value.include?("prefetch") || value.include?("prerender") }
  end

  def issue_pass
    verifier.generate([@spell.id, SecureRandom.urlsafe_base64(12)], expires_in: PASS_TTL)
  end

  def pass_nonce(pass)
    spell_id, nonce = verifier.verified(pass.to_s)
    nonce if spell_id == @spell.id
  end

  def spent?(pass)
    nonce = pass_nonce(pass)
    nonce.present? && Rails.cache.exist?(spent_key(nonce))
  end

  # Atomic, so the same pass can never run twice.
  def spend!(nonce)
    Rails.cache.write(spent_key(nonce), true, unless_exist: true, expires_in: PASS_TTL)
  end

  def spent_key(nonce)
    "touchstone:#{nonce}"
  end

  def verifier
    @verifier ||= ActiveSupport::MessageVerifier.new(
      Rails.application.key_generator.generate_key("touchstone_pass"),
      url_safe: true,
    )
  end
end

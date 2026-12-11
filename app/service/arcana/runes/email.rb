class Arcana::Runes::Email < Arcana::Runes::Base
  def transmute(value)
    case value
    when ::Email then value
    when ::ActiveRecord::Relation then transmute(value.one? ? value.first : value.to_a)
    else ::SoftAssign.call(::Email.new, @casting.transmute(value, :Hash))
    end
  end

  def find(id)
    @casting.user.emails.find(id)
  end

  def search(q, limit, order)
    limit = (limit.presence || 50).to_i.clamp(1..100)
    scoped = @casting.user.emails.query(q).page(1).per(limit)
    scoped = scoped.where(user: @casting.user)
    scoped = scoped.order(created_at: order) if [:asc, :desc].include?(order.to_s.downcase.to_sym)
    scoped
  end

  def id(email_data)
    email(email_data).id
  end

  def to(email_data)
    email(email_data).to
  end

  def from(email_data)
    email(email_data).from
  end

  def subject(email_data)
    email(email_data).subject
  end

  def text(email_data)
    email(email_data).text_body
  end

  def html(email_data)
    email(email_data).html_body
  end

  def timestamp(email_data)
    email(email_data).timestamp
  end

  def archive(email_data, boolean)
    email(email_data).then { |e|
      next false if e.id.blank?

      e.archive(boolean)
    }
  end

  def archived?(email_data)
    email(email_data).archived?
  end

  def delete_forever!(email_data)
    email(email_data).destroy!
    true
  end

  private

  def email(email_data)
    return email_data if email_data.is_a?(::Email)

    @casting.user.emails.find_by(id: transmute(email_data)[:id])
  end
end

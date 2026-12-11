class IndexController < ApplicationController
  skip_before_action :verify_authenticity_token
  skip_before_action :show_guest_banner, only: :home

  def json_lens
    render layout: false
  end

  # Ties the apps to this site, so a password saved for ardesian.com is
  # offered on each app's login page (the app's webcredentials entitlement is
  # the other half). Apple fetches it from exactly this path, as JSON.
  def apple_app_site_association
    team = ENV.fetch("PORTFOLIO_APNS_TEAM_ID", nil)
    apps = team.present? ? Apns.topics.map { |topic| "#{team}.#{topic}" } : []
    render json: { webcredentials: { apps: apps } }
  end

  def talk
    from_number = params["From"]
    body = params["Body"]
    squish_number = from_number.gsub(/[^0-9]/, "").last(10)
    from_user = User.find_by(phone: squish_number)

    if from_user.present?
      return head :ok if opening_garage?(from_user, body)

      spells = ::Arcana.invoke(from_user, :sms, { from: from_number, to: params["To"], body: body })
      return head :ok if spells.any?(&:counterspelled?)

      # TODO: If data has anything, interpret that and include with sms
      response, data = Incantation.speak(from_user, body)
      # Spells that counterspell without returning a string mean
      # "handled silently" — no SMS reply.
      SmsWorker.perform_async(from_number, response) if response.present?
      Notify.say("SMS from #{from_user.username}: #{body}")
    else
      Notify.say("SMS from #{from_number}: #{body}")
      # SmsWorker.perform_async(from_number, "Sorry- I'm not sure who you are. Please log in and add your phone number before using SMS.")
    end

    head :ok
  end

  private

  def opening_garage?(user, body)
    return false unless user.id.in?(whitelisted_garage_ids)

    direction = :open if body.match?(/\b(open)\b/)
    direction = :close if body.match?(/\b(close|shut)\b/)
    direction ||= :toggle if body.match?(/\b(toggle|garage)\b/)
    return false unless direction

    Incantation.speak(User.me, "#{direction} the garage")
    Notify.log("#{user.username} SMS: '#{body}' | #{direction} the garage")
    return true
  end

  def whitelisted_garage_ids
    [
      4, # Mom
      58_128, # Chelsea
    ]
  end
end

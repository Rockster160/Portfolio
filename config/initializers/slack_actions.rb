# Slack link controls, registered at boot. See Slack::Actions.
Rails.application.config.to_prepare do
  Slack::Actions.register(
    :familiar_retry,
    label: "🔄 Try Familiar again",
    run:   ->(_params) { Familiar::Outage.retry! },
  )
end

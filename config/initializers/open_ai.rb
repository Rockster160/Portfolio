::OpenAI.configure do |config|
  config.access_token = ENV.fetch("PORTFOLIO_OPENAI_KEY")
end

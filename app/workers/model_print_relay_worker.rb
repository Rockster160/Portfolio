# Hands a model to the Mini to slice (ModelPrint). A few tries covers a Mini that's
# restarting; after that it waits, and the Mini asks for it when it's back.
class ModelPrintRelayWorker
  include Sidekiq::Worker

  sidekiq_options queue: :default, retry: 5

  def perform(id)
    print = ModelPrint.find_by(id: id)
    return unless print&.waiting?

    MacAgent.slice(print.relay_payload)
  end
end

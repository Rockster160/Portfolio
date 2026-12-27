# Queues or starts a sliced model (ModelPrints::Placement). Never retried: a second
# try after an unclear answer could print the same thing twice.
class ModelPrintPlaceWorker
  include Sidekiq::Worker

  sidekiq_options queue: :default, retry: false

  def perform(id)
    print = ModelPrint.find_by(id: id)
    ModelPrints::Placement.call(print) if print
  end
end

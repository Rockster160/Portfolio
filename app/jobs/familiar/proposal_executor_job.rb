module Familiar
  class ProposalExecutorJob < ApplicationJob
    queue_as :default

    def perform(conversation_action_id, execute_ids=nil)
      Familiar::ProposalExecutor.perform(conversation_action_id, execute_ids)
    end
  end
end

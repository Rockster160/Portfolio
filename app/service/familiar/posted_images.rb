module Familiar
  # Pictures a spell posted into the thread while it ran. A spell's photo goes
  # out as a message of its own and its return value only says that it did, so
  # without the ids the turn talks about a frame it has never seen. With them it
  # can open each one with `view_image` before it says a word about it.
  module PostedImages
    module_function

    HOW = "It posted a still picture into the thread as a message of its own (%<ids>s), and " \
          "it shows up under your reply. Before you say anything about what's in it, open it " \
          "with `view_image` and that message id, and answer from what you actually see. " \
          "Never describe a picture you haven't opened, and don't say where in the thread it " \
          "sits.".freeze

    def add(result, ctx, since:)
      ids = ids_since(ctx.conversation, since)
      return result if ids.empty? || !result.is_a?(Hash)

      listed = ids.map { |id| "message #{id}" }.join(", ")
      result.merge(images: ids, how: [format(HOW, ids: listed), result[:how]].compact.join(" "))
    end

    def ids_since(conversation, since)
      return [] if conversation.nil?

      posted = conversation.messages.where(direction: :inbound, created_at: since..)
      posted.with_attached_files.order(:id).select { |message| message.model_image_names.any? }.map(&:id)
    end
  end
end

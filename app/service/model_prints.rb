# Sending 3D models to the printer. See ModelPrint for the steps.
module ModelPrints
  module_function

  # One print per part. "Now" can only mean the first, so the rest go in the queue
  # behind it. Each "next" goes ahead of the one before, so those are sent last one
  # first.
  def request!(user:, conversation:, parts:, timing:, copies: 1, settings: {})
    files = parts.map { |part| [part.name, part.bytes] }
    prints = ModelPrint.transaction {
      files.each_with_index.map { |(name, bytes), index|
        later = timing.to_sym == :now && index.positive?
        create!(
          name,
          bytes,
          user:         user,
          conversation: conversation,
          timing:       later ? :queued : timing,
          copies:       copies,
          settings:     settings,
        )
      }
    }
    ordered = timing.to_sym == :up_next ? prints.reverse : prints
    ordered.each { |print| ::AfterCommit.run { ModelPrintRelayWorker.perform_async(print.id) } }
    prints
  end

  def create!(name, bytes, **attributes)
    print = ModelPrint.new(name: ModelPrint.file_stem(name), **attributes)
    print.file.attach(ModelFiles.store(io: StringIO.new(bytes), name: name))
    print.save!
    print
  end

  # How it went, in the thread it was asked for in.
  def tell(print, text)
    ::Familiar::CompanionDelivery.deliver_plain(
      user:         print.user,
      conversation: print.conversation || ::Conversation.for_self_initiated(print.user),
      text:         text,
      metadata:     {
        "kind"           => "familiar_receipt",
        "model_print_id" => print.id,
        "self_initiated" => true,
      },
      push_title:   text.delete("*"),
    )
  end
end

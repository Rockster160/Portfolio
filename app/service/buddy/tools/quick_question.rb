Buddy::Tools.register(
  name:        :quick_question,
  summary:     "The owner wants Claude on the Mini to look into something in the app's code or " \
               "production data, or put data right: starts a quick read-only session.",
  description: <<~TXT,
    Start a quick Claude session on the Mini. It reads the app's code and
    production data without changing either, answers what it was asked, and
    can write a production script to put data right for the owner to approve.
    A change that needs code it offers to hand on as a build. It is handed the
    last messages in this thread, and posts a card here that its answer
    arrives on; a reply to the card reaches the session.

    Use it when they want something about the app looked into, explained or
    corrected: why something happened, what the code does, what is in the
    data, or a record that needs fixing.

    `question` is what to ask, as fully as they said it, in their words. Images
    they sent with the message go along with it on their own.
  TXT
  feature:     :mac,
  args:        {
    question: { type: :string, required: true, description: "What to ask or fix, in their words" },
  },
  # One question, asked once. Replaying it from a routine would open the same
  # session again every time.
  routinable:  false,
  confirm:     ->(payload, ctx) {
    question = payload[:question].to_s.strip
    raise "nothing to ask" if question.empty?

    resolved = { question: question }
    resolved[:message_id] = FeatureBuilder.latest_images_message(ctx.conversation)&.id
    { summary: "Ask: #{question.truncate(80)}", resolved: resolved.compact }
  },
  label:       ->(payload, _ctx) {
    { title: "🔎 #{payload[:question].to_s.truncate(60)}", sub: "quick question" }
  },
  merge_key:   ->(payload) { "quick_question:#{payload[:question].to_s.downcase.strip}" },
  execute:     ->(payload, ctx) {
    conversation = ctx.conversation || ByteConversation.for_self_initiated(ctx.user)
    raise "no thread to post the session in" if conversation.nil?

    message = conversation.byte_messages.find_by(id: payload[:message_id]) if payload[:message_id]
    build = FeatureBuilder.launch!(
      user:                  ctx.user,
      conversation:          conversation,
      request:               FeatureBuilder::Quick.brief(conversation, payload[:question]),
      title_from:            payload[:question],
      kind:                  :quick,
      attachment_signed_ids: message ? message.files.blobs.map(&:signed_id) : [],
    )

    { build_id: build.id, title: payload[:question].to_s.truncate(80) }
  },
  auto:        true,
  receipt:     ->(result, _ctx) { "Asked Claude on the Mini: **#{result[:title]}** 🔎" },
)

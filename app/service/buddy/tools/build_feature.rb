Buddy::Tools.register(
  name:        :build_feature,
  summary:     "The owner tells you to build, add or change something in the app's code: " \
               "starts a Feature Builder on the Mini, which writes it and opens a PR.",
  description: <<~TXT,
    Start a Feature Builder: a Claude session on the Mini that takes what the
    owner described, works out what already exists, writes the change in its
    own branch and opens a pull request for them to review. It posts a card in
    this thread that keeps up with the build, and a reply to that card reaches
    the session.

    Use it when they tell you to build, add, make or change something in the
    app itself - a screen, a setting, a behavior, a fix to its code - and want
    the work started now. Their instruction to go and build it is what this
    answers.

    `request` is what to build, as fully as they said it: every detail, name
    and constraint they gave, in their words. The builder reads only this, so
    anything left out is something it will have to ask about or guess. Images
    they sent with the message go along with it on their own.
  TXT
  feature:     :mac,
  args:        {
    request: {
      type:        :string,
      required:    true,
      description: "What to build, in their words, with every detail",
    },
  },
  # Each one is a session on the Mini and a branch of its own. Replaying one
  # from a routine would start the same build again every time.
  routinable:  false,
  confirm:     ->(payload, ctx) {
    request = payload[:request].to_s.strip
    raise "nothing to build" if request.empty?

    resolved = { request: request }
    resolved[:message_id] = FeatureBuilder.latest_images_message(ctx.conversation)&.id
    { summary: "Build: #{request.truncate(80)}", resolved: resolved.compact }
  },
  label:       ->(payload, _ctx) {
    { title: "🛠️ #{payload[:request].to_s.truncate(60)}", sub: "feature build" }
  },
  merge_key:   ->(payload) { "build_feature:#{payload[:request].to_s.downcase.strip}" },
  execute:     ->(payload, ctx) {
    conversation = ctx.conversation || ByteConversation.for_self_initiated(ctx.user)
    raise "no thread to post the build in" if conversation.nil?

    message = conversation.byte_messages.find_by(id: payload[:message_id]) if payload[:message_id]
    build = FeatureBuilder.launch!(
      user:                  ctx.user,
      conversation:          conversation,
      request:               payload[:request],
      attachment_signed_ids: message ? message.files.blobs.map(&:signed_id) : [],
    )

    { build_id: build.id, title: build.title }
  },
  auto:        true,
  receipt:     ->(result, _ctx) { "Building **#{result[:title]}** on the Mini 🛠️" },
)

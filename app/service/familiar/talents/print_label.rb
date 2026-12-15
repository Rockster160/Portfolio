# A QR label for one of their things, put in the thread as a card that shows the label as it will
# print, with Print. The Familiar app beside the label printer does the printing when they press it,
# as many times as they like, so nothing prints from this call.
Familiar::Talents.register(
  name:        :print_label,
  summary:     "Make a QR label sticker for a storage box, a board game, a spell or a short link " \
               "and show it in the thread with a Print button for their label printer.",
  description: <<~TXT,
    Make a QR label sticker for something of theirs and show it in the
    thread as a card: the label as it will print, a Print button for the
    label printer beside them, and Cancel. "Print the QR for that box",
    "print a label for the tea dragon game", "make me a sticker for the
    Garage Door spell", "print the label for that short link".

    Nothing prints from this call. The card is in the thread just above your
    reply; Print is theirs to press, and it stays there so they can print
    several. Say it's ready to print, never that it printed.

    `kind` is what the label is for, and `name` picks which one:
      box     - a storage box, by its name or its `#HANDLE`. Leave `name`
                out for the box filed most recently.
      game    - a board game, by name
      spell   - a spell, by name. Its label opens the spell's page with a
                cast button; `casts` true makes scanning it cast the spell
                straight away.
      link    - a short link, by its key
      address - any web address, as `name`, with `title`

    `title` replaces the words printed above the code, for "call it Camping
    Gear" or when they ask for different wording. Asking again for the same
    thing with a new title replaces the card that's still open.
  TXT
  feature:     :labels,
  args:        {
    kind:  {
      type:        :enum,
      required:    true,
      values:      %i[box game spell link address],
      description: "What the label is for",
    },
    name:  { type: :string, required: false, description: "Its name, handle, key or address" },
    title: { type: :string, required: false, description: "Words above the code, if not its name" },
    casts: {
      type:        :boolean,
      required:    false,
      default:     false,
      description: "A spell's label casts it when scanned",
    },
  },
  auto:        true,
  answers:     true,
  acts:        true,
  # A label is printed from the card when they're at the printer, never on a schedule.
  ritual_step: false,
  confirm:     ->(payload, ctx) {
    label = LabelPrinter::Labels.resolve!(
      ctx.user,
      kind:  payload[:kind],
      name:  payload[:name],
      title: payload[:title],
      casts: payload[:casts] == true,
    )
    { summary: "QR label for #{label[:title]}", resolved: { label: label } }
  },
  label:       ->(payload, _ctx) {
    title = payload[:label].to_h.with_indifferent_access[:title]
    "🏷️ #{title || payload[:name] || "QR label"}"
  },
  execute:     ->(payload, ctx) {
    label = payload[:label].to_h.symbolize_keys
    LabelPrinter::Card.post!(
      user:         ctx.user,
      conversation: ctx.conversation || Conversation.for_self_initiated(ctx.user),
      label:        label,
    )
    {
      title: label[:title],
      url:   LabelPrinter::Card.href(label[:url]),
      how:   "The label card is in the thread just above your reply, with Print. " \
             "Nothing has printed.",
    }
  },
)

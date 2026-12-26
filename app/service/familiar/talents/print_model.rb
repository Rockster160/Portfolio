# A 3D model, from a file they sent or a link, sliced on the Mini and put on the
# printer's queue or started. See ModelPrint for the steps after this call.
Familiar::Talents.register(
  name:        :print_model,
  summary:     "Print a NEW 3D model from a link or a model file they sent (STL, 3MF, zip): slices " \
               "it, then starts it, or queues it if the printer is busy. For \"print this\" with a link or file.",
  description: <<~TXT,
    Slice a 3D model and put it on the 3D printer. For a model that has not been
    on the printer before: a link they pasted, or a model file they attached,
    which shows in the thread as `[attached model file: name]`.

    Call it straight away with what they gave you. Leave `url` out to use the
    file they attached most recently. Never make up a link.

    `when` is `queue` unless they say otherwise, and that already starts it by
    itself when nothing is printing or in line and the bed is clear. `next` is the
    same, but goes to the front of the line. `now` is only for when they ask to
    skip the line: "print it now", "start it before the others".

    What comes back, in this same turn:

    - `sent`: it's being sliced. That takes a minute or so, and a message lands
      here by itself with how long the print is and where it ended up. Say it's
      on its way. It is not printing or queued yet, so don't say it is.
    - `choose`: there are several models, listed. Nothing was sent. Ask which
      they want, then call this again with `parts`.
    - `download`: that site only lets a person download. Nothing was sent. Tell
      them to open the link, tap Download, and attach the file here with the
      paperclip. Keep any settings they gave for when it arrives.

    Leave every setting out unless they ask for it. Without them it's sliced the
    way every print here is. "Strong" is more `walls` and `infill`; "won't stick"
    is `adhesion` brim; overhangs or "with supports" is `supports`.
  TXT
  feature:     :arcana,
  args:        {
    url:      { type: :string, required: false, description: "The link. Omit to use the file they attached" },
    parts:    { type: :string, required: false, description: "Which models, comma separated, or `all`" },
    when:     {
      type:        :enum,
      required:    false,
      default:     :queue,
      values:      [:queue, :next, :now],
      description: "queue (starts if nothing is ahead), front of the queue, or now",
    },
    copies:   { type: :integer, required: false, default: 1, description: "How many of each" },
    quality:  {
      type:        :enum,
      required:    false,
      values:      ModelPrint::QUALITIES,
      description: "draft is fastest, ultra is finest",
    },
    supports: { type: :boolean, required: false, description: "Print supports under overhangs" },
    adhesion: {
      type:        :enum,
      required:    false,
      values:      ModelPrint::ADHESIONS,
      description: "What helps it stick to the bed",
    },
    vase:     { type: :boolean, required: false, description: "Hollow, one spiral wall, no top" },
    walls:    { type: :integer, required: false, description: "How many walls, 1 to 6" },
    infill:   { type: :integer, required: false, description: "Infill percent, 0 to 100" },
    scale:    { type: :integer, required: false, description: "Size as a percent of the original" },
  },
  auto:        true,
  answers:     true,
  acts:        true,
  # A file or a link belongs to the moment it was sent.
  ritual_step: false,
  confirm:     ->(payload, ctx) {
    raise "there's no 3D printer set up for this household" if PrinterCommand.owner(ctx.user).nil?

    copies = (payload[:copies] || 1).to_i
    raise "copies goes from 1 to #{ModelPrint::MAX_COPIES}" unless copies.between?(1, ModelPrint::MAX_COPIES)

    { summary: "Print a model", resolved: { copies: copies } }
  },
  label:       ->(payload, _ctx) { { title: "Print a model", sub: payload[:url].presence } },
  execute:     ->(payload, ctx) {
    begin
      files = ModelFiles.latest_in(ctx.conversation) if payload[:url].blank?
      raise "there's no model file in this thread to print, and no link" if files == []

      source = files ? ModelFiles::Source.from_blobs(files) : ModelFiles::Source.from_link(payload[:url])
      raise "there are no models in that zip" if source.parts.empty?
    rescue ModelFiles::Download::ByHand => e
      next {
        download: payload[:url],
        site:     e.site,
        how:      "Nothing was sent. #{e.site} only lets a person download it: they open the link, " \
                  "tap Download, and attach the file here with the paperclip.",
      }
    end

    parts = source.pick(payload[:parts])
    if parts.empty?
      next {
        choose: source.names,
        how:    "Nothing was sent. Ask which of these they want, then call this again with `parts`.",
      }
    end

    timing = { queue: :queued, next: :up_next, now: :now }.fetch((payload[:when] || :queue).to_sym)
    settings = payload.slice(:quality, :supports, :adhesion, :vase, :walls, :infill, :scale).compact
    prints = ModelPrints.request!(
      user:         ctx.user,
      conversation: ctx.conversation,
      parts:        parts,
      timing:       timing,
      copies:       payload[:copies] || 1,
      settings:     settings,
    )
    names = prints.map(&:name)
    if ctx.conversation
      Familiar::ActivityChip.post!(
        conversation: ctx.conversation,
        user:         ctx.user,
        talent_name:  :print_model,
        body:         "Slicing **#{names.join(", ")}**",
        payload:      { names: names },
      )
    end

    {
      sent: names,
      how:  "Being sliced now, and not queued or printing yet. A message lands here by itself " \
            "when it is, with how long it takes.",
    }
  },
)

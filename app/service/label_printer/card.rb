module LabelPrinter
  # A QR label in the thread, ready to print: the card as it will come out, with Print and Cancel.
  # The device beside the printer does the printing, so Print is drawn by the Familiar app from what
  # its Bluetooth can see. Printing doesn't close the card, since one label is often several
  # stickers; Cancel or Done does.
  #
  # The message holds what the label says, fixed when it was asked for, and how many have printed.
  module Card
    module_function

    KIND = "label_print".freeze

    def post!(user:, conversation:, label:)
      supersede!(user, conversation, label)
      ::Familiar::CompanionDelivery.deliver_plain(
        user:         user,
        conversation: conversation,
        text:         "**QR label: #{label[:title]}**\n[#{label[:url]}](#{href(label[:url])})",
        metadata:     {
          "kind"    => KIND,
          "label"   => label.stringify_keys.transform_values { |value| value&.to_s },
          "printed" => 0,
        },
        push:         false,
      )
    end

    # A label's address is printed without its scheme to keep the QR small, and only an address
    # with one is a link in the app.
    def href(url)
      url.to_s.match?(%r{\A\w+://}) ? url.to_s : "https://#{url}"
    end

    def card?(message)
      message.metadata.is_a?(Hash) && message.metadata["kind"] == KIND
    end

    def find!(user, id)
      message = Message.where(user_id: user.id).find(id)
      raise ActiveRecord::RecordNotFound unless card?(message)

      message
    end

    def label(message)
      message.metadata.to_h["label"].to_h.symbolize_keys
    end

    def open?(message)
      meta = message.metadata.to_h
      !meta["closed"] && !meta["superseded"]
    end

    def job(message)
      Job.bytes(canvas(message))
    end

    def printed!(message)
      raise ArgumentError, "this label is closed" unless open?(message)

      update!(message, "printed" => message.metadata.to_h["printed"].to_i + 1)
    end

    def close!(message)
      update!(message, "closed" => true)
    end

    # An earlier card for the same label, still open in this thread, once it's asked for again
    # with a different title or address.
    def supersede!(user, conversation, label)
      Message.where(user_id: user.id, conversation_id: conversation.id).where(
        "messages.metadata->>'kind' = ?",
        KIND,
      ).find_each { |message|
        same = self.label(message).values_at(:kind, :id) == [label[:kind].to_s, label[:id]&.to_s]
        next unless same && open?(message)

        update!(message, "superseded" => true)
      }
    end

    def update!(message, changes)
      message.update!(metadata: message.metadata.to_h.merge(changes))
      broadcast!(message)
      message
    end

    def broadcast!(message)
      MonitorChannel.broadcast_to(message.user, {
        id:      :familiar,
        channel: :familiar,
        data:    { kind: :message, message: message.as_wire, update: true },
      })
    end

    def canvas(message)
      label = label(message)
      QrLabel.canvas(label[:url].to_s, title: label[:title].to_s)
    end

    # What the client draws the card from.
    def wire(message)
      meta  = message.metadata.to_h
      label = label(message)
      {
        id:         message.id,
        title:      label[:title],
        url:        label[:url],
        href:       href(label[:url]),
        kind:       label[:kind],
        printed:    meta["printed"].to_i,
        closed:     meta["closed"] == true,
        superseded: meta["superseded"] == true,
        preview:    "data:image/png;base64,#{Base64.strict_encode64(canvas(message).to_blob)}",
      }
    end

    # How the familiar sees the card in its history: what it's for, and how it went.
    def standin(message)
      meta  = message.metadata.to_h
      label = label(message)
      printed = meta["printed"].to_i
      state = (
        if meta["superseded"]
          "replaced by a newer card"
        elsif meta["closed"]
          "closed after #{printed} printed"
        else
          "open, #{printed} printed so far"
        end
      )
      "[QR label card for #{label[:title]} (#{href(label[:url])}), shown to them to print - #{state}]"
    end
  end
end

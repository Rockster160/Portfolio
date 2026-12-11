module Familiar
  module VoiceNotes
    # The shape of one line of notes: the pause as heard, and who said which
    # part of it when that's known.
    module Lines
      module_function

      # Everything heard, as said, for the "Raw notes" button: lines taken back
      # included and marked, and who said what beside the words when known.
      def raw(message)
        VoiceNotes.heard_of(message).map { |line|
          runs = Array(line["runs"]).map { |run| { speaker: label(run), text: run["text"] } }
          {
            at:      VoiceNotes.clock(message.user, line["at"]),
            said_at: line["at"],
            text:    line["text"],
            runs:    runs.presence,
            removed: line["removed_at"].present?,
          }
        }
      end

      def timed(message, lines)
        lines.flat_map { |line|
          at = VoiceNotes.clock(message.user, line["at"])
          turns(line).map { |who, said| "[#{at}] #{"#{who}: " if who}#{said}" }
        }.join("\n")
      end

      # The notes as the thread shows them. Lines with speakers run together
      # while the same person is talking, so a meeting reads as its back and
      # forth.
      def body(lines)
        parts = lines.flat_map { |line| turns(line) }
        return parts.map(&:last).join("\n\n") if parts.none?(&:first)

        parts.chunk_while { |before, turn| before.first == turn.first }.map { |run|
          said = run.map(&:last).join(" ")
          run.first.first ? "**#{run.first.first}:** #{said}" : said
        }.join("\n\n")
      end

      # A line as [speaker label or nil, words] pairs: by who said each part
      # when that's known, else the whole line as heard.
      def turns(line)
        parts = Array(line["runs"])
        return [[nil, line["text"]]] if parts.empty?

        parts.map { |run| [label(run), run["text"]] }
      end

      # Who said which part of a pause, as the page sent it. Kept only when at
      # least one part is placed: otherwise the line as heard says it all.
      def runs(given)
        kept = Array(given).filter_map { |run|
          run = run.to_h.stringify_keys
          text = run["text"].to_s.squish
          next if text.empty?

          number = run["speaker"].to_s[/\A\d+\z/]&.to_i
          { "speaker" => (number if number&.positive?), "text" => text }.compact
        }
        kept if kept.any? { |run| run["speaker"] }
      end

      def label(run)
        RecordingTranscript.label(run["speaker"]) if run["speaker"]
      end

      # `heard` with `said` kept in it, and :added for a new line, :replaced for
      # new words on one kept already (when it started stays), or nil when
      # nothing changed. A line taken back stays taken back.
      #
      # A new line goes in by when it was said, so a stretch read off the
      # recording afterwards sits where it happened rather than at the end.
      def keep(heard, said)
        index = said["id"] && heard.index { |old| old["id"] == said["id"] }
        return [insert(heard, said), :added] if index.nil?

        old = heard[index]
        same = old.values_at("text", "runs") == said.values_at("text", "runs")
        return [heard, nil] if old["removed_at"] || same

        kept = heard.dup
        kept[index] = old.except("runs").merge(said.except("at"))
        [kept, :replaced]
      end

      def insert(heard, said)
        at = Time.zone.parse(said["at"].to_s)
        before = heard.rindex { |old| Time.zone.parse(old["at"].to_s) <= at }
        position = at && heard.any? ? (before || -1) + 1 : heard.length
        heard.dup.insert(position, said)
      end

      # When a line was said: the page's word for it, within the last day,
      # else now.
      def said_at(at)
        given = at.present? ? Time.zone.parse(at.to_s) : nil
        given&.between?(1.day.ago, Time.current) ? given : Time.current
      rescue ArgumentError
        Time.current
      end
    end
  end
end

module Undo
  # Puts back every effect of one interaction, newest first, inside an
  # interaction of its own. That interaction records each change the walk
  # makes, through the same capture as anything else, which is what a redo
  # later walks back.
  #
  # An effect is only put back while it still holds what the interaction left
  # there. Anything touched since is kept and named in the reply. A row with
  # others hung off it since refuses the whole walk before it starts.
  class Walk
    Result = Struct.new(
      :title,
      :redoing,
      :applied,
      :kept,
      :notes,
      :interaction,
      keyword_init: true,
    ) {
      # "Couldn't" only when everything it could have put back was kept. An
      # undo of a print alone has nothing to put back, and still did its job.
      def reply
        head = (
          if applied.positive? || kept.zero?
            "#{redoing ? "Redid" : "Reverted"} #{title}"
          else
            "Couldn't #{redoing ? "redo" : "revert"} #{title}"
          end
        )
        [head, *notes.uniq].join(". ")
      end
    }

    def initialize(user, target, title:, redoing: false)
      @user = user
      @target = target
      @title = title
      @redo = redoing
    end

    def call
      Undo.check!(@target, title: @title, redoing: @redo)
      result = Result.new(title: @title, redoing: @redo, applied: 0, kept: 0, notes: [])
      label = "#{@redo ? "redo" : "undo"} #{@title}"
      Interaction.start(@user, source: :undo, label: label) { |interaction|
        Undo.reverting {
          Jil::RefreshCoalescer.coalesce {
            @target.effects.order(id: :desc).each { |effect| apply(effect, result) }
          }
        }
        result.interaction = interaction&.persist!
        interaction&.update!(reverts: @target)
      }
      result
    end

    private

    def apply(effect, result)
      outcome = (
        case effect.kind.to_sym
        when :record then Records.revert(effect)
        when :device then Devices.revert(effect)
        when :descriptor then Descriptors.revert(effect)
        when :one_way then one_way(effect)
        end
      )
      tally(outcome, result)
    rescue StandardError => e
      Rails.logger.warn("[Undo] effect ##{effect.id}: #{e.class}: #{e.message}")
      ::Jil::Errors.report(e)
      result.kept += 1
      result.notes << "Couldn't put back the #{effect.title}"
    end

    # A redo never repeats something that went out of the house; the undo it
    # walks back recorded none, but an undo of a print still has to say so.
    def one_way(effect)
      return :done if @redo

      [:note, "#{effect.title.upcase_first} can't be taken back"]
    end

    def tally(outcome, result)
      kind, note = Array(outcome)
      result.applied += 1 if kind == :applied
      result.kept += 1 if kind == :skipped
      result.notes << note if note.present?
    end
  end
end

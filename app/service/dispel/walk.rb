module Dispel
  # Puts back every effect of one interaction, newest first, inside an
  # interaction of its own. That interaction records each change the walk
  # makes, through the same capture as anything else, which is what a recast
  # later walks back.
  #
  # An effect is only put back while it still holds what the interaction left
  # there. Anything touched since is kept and named in the reply. A row with
  # others hung off it since refuses the whole walk before it starts.
  class Walk
    Result = Struct.new(
      :title,
      :recasting,
      :applied,
      :kept,
      :notes,
      :interaction,
      keyword_init: true,
    ) {
      # "Couldn't" only when everything it could have put back was kept. An
      # dispel of a print alone has nothing to put back, and still did its job.
      def reply
        head = (
          if applied.positive? || kept.zero?
            "#{recasting ? "Recast" : "Reverted"} #{title}"
          else
            "Couldn't #{recasting ? "recast" : "revert"} #{title}"
          end
        )
        [head, *notes.uniq].join(". ")
      end
    }

    def initialize(user, target, title:, recasting: false)
      @user = user
      @target = target
      @title = title
      @recast = recasting
    end

    def call
      Dispel.check!(@target, title: @title, recasting: @recast)
      result = Result.new(title: @title, recasting: @recast, applied: 0, kept: 0, notes: [])
      label = "#{@recast ? "recast" : "dispel"} #{@title}"
      Interaction.start(@user, source: :dispel, label: label) { |interaction|
        Dispel.reverting {
          Arcana::RefreshCoalescer.coalesce {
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
      Rails.logger.warn("[Dispel] effect ##{effect.id}: #{e.class}: #{e.message}")
      ::Arcana::Errors.report(e)
      result.kept += 1
      result.notes << "Couldn't put back the #{effect.title}"
    end

    # A recast never repeats something that went out of the house; the dispel it
    # walks back recorded none, but a dispel of a print still has to say so.
    def one_way(effect)
      return :done if @recast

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

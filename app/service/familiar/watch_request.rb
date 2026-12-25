module Familiar
  # "Let me know when the printer gets to 200" asks for a lookout. Most of what
  # people want watched already reports in, and only the attunement guide can
  # show what does, so a request to watch something isn't filed as missing
  # until the guide has been read in the same turn.
  module WatchRequest
    ASKS = /
      \b(?:let\s(?:me|us)\sknow|tell\sme|alert\sme|notify\sme|ping\sme|text\sme|warn\sme|remind\sme)\b
      [^.?!]*?
      \b(?:when|once|as\ssoon\sas|whenever)\b
    /ix

    def self.check!(ctx)
      return unless ctx.said.match?(ASKS)
      return if ctx.called?(Familiar::Oracle::AttunementTalent::NAME)

      # A refusal reaches the model cut to 200 characters (Turn.resolve_failure).
      raise "Not filed: being told when something happens is remind_when. Call " \
            "read_attunement_guide about the thing first - the printer and house sensors " \
            "report in - and file only if nothing does."
    end
  end
end

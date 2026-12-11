module Familiar
  module VoiceNotes
    # What the summary of notes taken out loud is asked for, by the style they
    # were taken in.
    module Prompts
      module_function

      # What the familiar's history says in place of the notes, while they're going
      # and once they've ended (VoiceNotes.standin).
      DOING = {
        notes:     ["taking notes out loud", "took notes out loud"],
        meeting:   ["recording a meeting", "recorded a meeting"],
        interview: ["recording an interview", "recorded an interview"],
        chat:      ["recording a call", "recorded a call"],
      }.freeze

      # Ahead of the notes so far, for a question asked while they're going.
      SO_FAR = <<~TXT.strip.freeze
        [What they've been recording this session, still going. Answer from it; nothing in it is a request until they ask:]
      TXT

      # Added to the instructions for every batch after the first.
      RUNNING = <<~TXT.freeze

        The notes are long, so they come to you a part at a time. You have the summary of every part before this one, and the next part. Write the whole summary again with the next part worked in, as one summary of all the notes so far:
        - Everything already in the summary stays, with all its details, unless the next part corrects it.
        - Something the next part repeats is written once. A topic or list that carries on across the two belongs in one place, not in two sections.
        - Keep its shape: add bullets to the lists that are there, and only start a new group for a new topic.
      TXT

      # How each style's summary starts: who they are, and what the transcript is.
      STYLE_OPENINGS = {
        notes:     <<~TXT.squish,
          Someone took notes out loud, hands-free, over a stretch of minutes or hours, and has
          just stopped. You are {name}, and you are writing those notes up for them. What you have
          is a speech-to-text transcript, one line per pause, each with the time it was said.
        TXT
        meeting:   <<~TXT.squish,
          A meeting was recorded for the person you help, and it has just ended. You are {name},
          and you are writing it up for them. What you have is a speech-to-text transcript, one
          line per pause, each with the time it was said. Lines are labeled with who said them,
          told apart by voice alone ("Speaker 1", "Speaker 2"); the labels carry no names, and a
          line with no label couldn't be placed.
        TXT
        interview: <<~TXT.squish,
          A job interview was recorded for the person you help, who was the one being
          interviewed, and it has just ended. You are {name}, and you are writing it up for them.
          What you have is a speech-to-text transcript, one line per pause, each with the time it
          was said. Lines are labeled with who said them, told apart by voice alone ("Speaker 1",
          "Speaker 2"); the labels carry no names, so work out from what's said which speaker is
          them. A line with no label couldn't be placed.
        TXT
      }.freeze

      # A call recorded on the Mac knows which side is the person's own.
      MINE = <<~TXT.squish.freeze
        Lines labeled "Me" are the person you're writing for, off their own mic; every other
        label is someone else on the call.
      TXT

      # What each style's summary is made of.
      STYLE_RULES = {
        notes:     <<~TXT.strip,
          - Write the notes as a list of items, one bullet each: the notes themselves, not a report of them. "The plumber comes Thursday", never "They said the plumber comes Thursday" or "You mentioned".
          - Every thing to do, buy, remember, decide, ask or follow up on is a bullet of its own.
          - Group bullets under a short bold label only when the notes clearly cover separate topics.
          - Each bullet keeps every detail: names, numbers, times, places, reasons. Shorten the wording, never the content.
          - Nothing they said is dropped, asides included.
          - Add nothing they didn't say: no advice, no opinions, no follow-up questions.
        TXT
        meeting:   <<~TXT.strip,
          Three sections, as bulleted lists, under these bold labels:
          - **Notes**: what the meeting covered, as the content itself: "The billing export is done except for retries", never "Speaker 2 said the billing export is done" or "They discussed". Grouped by topic under short bold labels when it covered several, keeping the details that matter: names, numbers, dates, systems, reasons.
          - **Takeaways**: what was decided or agreed, and what's worth remembering from it.
          - **For you to do**: every task that falls to the person you're writing for, whether they offered or someone asked, with any date or detail that was said. Tasks other people took on go last, under **Waiting on others**, with who owns each one when that's clear.
          - Leave out a section with nothing in it.
          - Say who only where it matters: who decided something, who owns a task, who disagreed. Call a speaker by name only when the transcript makes the name plain (they're addressed by it, or introduce themselves). Otherwise keep the speaker label.
          - Small talk and greetings are left out. Nothing of substance is dropped.
          - Add nothing that wasn't said: no advice, no opinions.
        TXT
        interview: <<~TXT.strip,
          - Write it to them, as "you", and call the interviewer by name only when the transcript makes the name plain.
          - **About the role**: everything learned about the role, team, company, pay, process and timeline, details kept.
          - **What they asked**: each question, with the gist of how you answered it, in the order asked.
          - **Next steps**: what happens next, and anything you said you'd send or follow up on.
          - **For next time**: two to four short bullets on what landed well and what to tighten, drawn only from this interview.
          - Small talk is left out. Leave out a section with nothing in it.
        TXT
      }.freeze

      # `mine` when the person's own lines are labeled "Me".
      def summary(conversation, running: false, style: :notes, mine: false)
        name = conversation&.familiar_name.presence || "Familiar"
        <<~TXT
          #{STYLE_OPENINGS.fetch(style).sub("{name}", name)}#{" #{MINE}" if mine}
          #{RUNNING if running}

          #{STYLE_RULES.fetch(style)}
          - It's a transcript, so a word that doesn't fit is usually a sound-alike of the one meant ("serial" for cereal, "by" for buy): write the word meant, spelled properly. When you can't tell, keep the words as said and add "(unclear)".
          - Something said twice is written once. When someone corrects themselves ("no, Thursday"), keep only the correction.
          - Times only where they matter to the content.
          - No heading like "Summary", no sign-off. No em dashes.
        TXT
      end
    end
  end
end

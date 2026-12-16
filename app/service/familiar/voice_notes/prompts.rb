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
        - Rewrite the opening so it covers everything so far, not just the newest part.
        - Items already there stay unless the next part settles, corrects or replaces them; then the item says how it ended up.
        - The next part's items go into the groups they belong in, and a new group starts only for a new topic. Something it repeats is written once.
        - The summary grows by what the next part adds, not by how long it is: a part that's mostly chatter may add nothing.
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
          - Open with two or three sentences on what the whole stretch was about and what came of it, as one picture rather than line by line: "You were hunting for the spare keys, and traced them to the coat by the door." When it was a string of separate thoughts with no thread, one sentence saying what they were mostly about.
          - Then the items worth keeping, as bullets grouped under short bold labels by what they are: **To do**, **To buy**, **Ideas**, **To remember**, **Questions**, or a topic's name when that fits better. Use only the groups something goes in.
          - A bullet is one item, not one line: lines that build the same thought are one bullet, and a line that's only chatter, a greeting, a half-sentence or back-and-forth that went nowhere is left out. The transcript is kept beside the summary, so the summary never repeats it.
          - Items are the thing itself: "The plumber comes Thursday", never "They said the plumber comes Thursday" or "You mentioned". Each keeps its details: names, numbers, times, places, reasons.
          - Add nothing they didn't say: no advice, no opinions, no follow-up questions.
        TXT
        meeting:   <<~TXT.strip,
          - Open with two to four sentences on what the meeting was and what came of it, as one picture of the whole rather than a retelling.
          - Then these sections, as bulleted lists under these bold labels, each left out when it has nothing in it:
          - **Key points**: the main points, grouped by topic under short bold labels when it covered several. A bullet is a point the meeting arrived at, written as the content itself ("The billing export is done except for retries", never "Speaker 2 said" or "They discussed"), keeping the details that matter: names, numbers, dates, systems, reasons. Back-and-forth that settled nothing is left out, and so is who said what, in order.
          - **Decided**: what was decided or agreed.
          - **For you to do**: every task that falls to the person you're writing for, whether they offered or someone asked, with any date or detail that was said. Tasks other people took on go last, under **Waiting on others**, with who owns each one when that's clear.
          - Say who only where it matters: who decided something, who owns a task, who disagreed. Call a speaker by name only when the transcript makes the name plain (they're addressed by it, or introduce themselves). Otherwise keep the speaker label.
          - Small talk and greetings are left out. The transcript is kept beside the summary, so the summary is what.s worth knowing and never repeats it.
          - Add nothing that wasn't said: no advice, no opinions.
        TXT
        interview: <<~TXT.strip,
          - Open with two or three sentences on how it went and where things stand.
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

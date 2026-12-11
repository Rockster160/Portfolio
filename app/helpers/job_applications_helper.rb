# Dates on the interview tracker. Everything here is either an appointment or
# something owed by a date, so it's read to plan around — which means the
# weekday is the part that matters. "Sep 7" needs a calendar lookup before it
# means anything; "Monday, Sep 7" is already the answer.
module JobApplicationsHelper
  def interview_day(time, at_time: true)
    return nil if time.blank?

    time.strftime(at_time ? "%A, %b %-d at %-I:%M %p" : "%A, %b %-d")
  end

  # How long something has been sitting on him, for the "Waiting on you" strip.
  #
  # Age rather than a date, because the question this strip answers is "which of
  # these have I been ignoring" — and "Sep 26" needs arithmetic before it says
  # that. `time_ago_in_words` is the wrong shape here too: "9 days" is the whole
  # of what matters and "about 9 days" is longer and vaguer.
  def waiting_age(time, now: Time.current)
    return nil if time.blank?

    days = (now.to_date - time.to_date).to_i
    case days
    when ..0 then "today"
    when 1   then "yesterday"
    else          "#{days} days"
    end
  end

  # How many days an application has been sitting still, for the standings
  # table. Going quiet is the one thing that happens to a promising
  # application without anybody writing it down, so it is the column worth
  # having beside how far the thing got.
  def standing_age(time, now: Time.current)
    return nil if time.blank?

    days = (now.to_date - time.to_date).to_i
    days.positive? ? "#{days}d" : "today"
  end

  # A note body, verbatim, with its links clickable.
  #
  # The body is printed as typed rather than through `simple_format` — the
  # indentation somebody used to hang sub-notes under a line is part of what
  # they wrote — and that is still true here. This turns two things into
  # anchors and changes nothing else:
  #
  #   [what was sent](https://…)   a markdown link, the same shape Familiar accepts
  #   https://…                    a bare URL, because every note written
  #                                before this one has them
  #   ![Photo](/interviews/…)      a picture pasted into the body
  #
  # A URL that is not plainly http(s) is left exactly as it was written. The
  # local job hunter puts `http://localhost:8790/...` in these, which is the
  # link most worth having and the kind a stricter check would throw away.
  #
  # The leading `!` is captured rather than matched on its own so a picture and
  # a link are found in one pass: scanning for links first would eat the
  # `[Photo](…)` out of an embed and leave the `!` behind as text.
  MD_EMBED = /(!?)\[([^\]\n]+)\]\(([^)\s]+)\)/
  BARE_URL = %r{\bhttps?://[^\s<>"'\]]+}
  SAFE_URL = %r{\Ahttps?://[^\s<>"']+\z}i

  # Only a path this app serves renders as a picture, and only one of HIS - see
  # `JobApplicationsController#note_image`. An embed pointing anywhere else
  # stays the text that was typed, so a note cannot pull an image off another
  # site and nothing in a body can quietly fetch a tracking pixel.
  NOTE_IMAGE = %r{\A/interviews/note_images/\d+\z}

  # Sentence punctuation that a URL at the end of a sentence collects and does
  # not own. "at https://x.test/a, then" links `…/a`, not `…/a,`.
  TRAILING = /[.,;:!?)\]]+\z/

  def note_body(text)
    rest = text.to_s
    out = +""

    while (hit = MD_EMBED.match(rest))
      out << autolink(hit.pre_match)
      out << (
        if hit[1] == "!"
          note_image(hit[3], hit[2], instead: hit[0])
        else
          note_link(hit[3], hit[2], instead: hit[0])
        end
      )
      rest = hit.post_match
    end
    out << autolink(rest)

    out.html_safe # rubocop:disable Rails/OutputSafety -- every branch escapes
  end

  private

  # Escapes as it goes rather than escaping the whole chunk first, so nothing is
  # ever escaped twice: the anchors this builds would come back out as text, and
  # an `&` inside a URL would become `&amp;amp;`.
  def autolink(chunk)
    rest = chunk.to_s
    out = +""

    while (hit = BARE_URL.match(rest))
      out << ERB::Util.html_escape(hit.pre_match)
      url = hit[0]
      link = url.sub(TRAILING, "")
      out << note_link(link, link)
      out << ERB::Util.html_escape(url[link.length..].to_s)
      rest = hit.post_match
    end

    out << ERB::Util.html_escape(rest)
    out
  end

  # `instead` is what to show when the link is refused — the markdown as it was
  # typed, so a note never quietly loses the thing it was pointing at.
  def note_link(url, label, instead: nil)
    return ERB::Util.html_escape(instead || label).to_s unless url.to_s.match?(SAFE_URL)

    %(<a href="#{ERB::Util.html_escape(url)}" target="_blank" rel="noopener">#{ERB::Util.html_escape(label)}</a>)
  end

  # Wrapped in a link to itself, so a picture in a note opens full size the way
  # the one in the message it came from would.
  def note_image(url, label, instead: nil)
    return ERB::Util.html_escape(instead || label).to_s unless url.to_s.match?(NOTE_IMAGE)

    src = ERB::Util.html_escape(url)
    alt = ERB::Util.html_escape(label)
    %(<a href="#{src}" target="_blank" rel="noopener" class="note-image">) +
      %(<img src="#{src}" alt="#{alt}" loading="lazy"></a>)
  end
end

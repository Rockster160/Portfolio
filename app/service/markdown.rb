class Markdown
  include ActionView::Helpers::UrlHelper, ActionView::Helpers::TagHelper

  attr_accessor :text

  # `+++ Title` opens a drawer, `+++v Title` opens one that starts expanded, and
  # a bare `+++` closes the innermost open one.
  DRAWER_OPEN = /\A\+\+\+(?<expanded>v)?(?:[ \t]+(?<title>\S.*?))?[ \t]*\z/
  DRAWER_CLOSE = /\A\+\+\+[ \t]*\z/

  # A tokenized block, or a line the block rules turned into a heading, rule or
  # centered line.
  BLOCK = /(%%\w{8}%%|^<(?:h[1-6]|hr|div)\b[^\n]*$)/

  # `![alt|300](url)` caps an image at 300px wide, `|300x200` at 300 by 200, and
  # `|50%` at half the width.
  IMAGE_SIZE = /\A(?<alt>.*?)\s*\|\s*(?<width>\d+(?:px|%)?)?(?:\s*x\s*(?<height>\d+(?:px)?))?\s*\z/

  # `[arcana:12]` or `[arcana:12?name=PLA]` drops the output of spell 12 into the page.
  ARCANA_EMBED = /\[arcana:\s*(\d+)(?:\?([^\]\s]*))?\]/

  # `embeds: false` leaves `[arcana:...]` as written, for text that is itself the output
  # of an embed, so a spell that returns its own marker can't load itself forever.
  def initialize(text, user: nil, embeds: true)
    @raw = text
    @text = text
    @tokens = {}
    @user = user
    @embeds = embeds
  end

  def to_html
    wrap(inner_html, :div, class: "markdown-container").html_safe
  end

  # The rendered markup without the container, for places that sit inline.
  def inner_html
    @text = extract_drawers(@text.to_s.delete("\r"))
    @text = ::ERB::Util.html_escape(@text)
    replace(
      /```(?<language>\w*)\n?(?<content>.*?)\n?```/m                            => code_block_wrapper,
      /^# (.*?)$/                                                               => wrap('\1', :h1),
      /^## (.*?)$/                                                              => wrap('\1', :h2),
      /^### (.*?)$/                                                             => wrap('\1', :h3),
      /^#### (.*?)$/                                                            => wrap('\1', :h4),
      /^##### (.*?)$/                                                           => wrap('\1', :h5),
      /^###### (.*?)$/                                                          => wrap('\1', :h6),
      /^: (.*?) :$/                                                             => wrap(
        '\1', :div,
        class: "md-center", style: "text-align: center;"
      ),
      /^\s*(-{3,}|={3,}|—{1,})\s*$/                                             => tag.hr,
      /^&gt;.*(?:\n&gt;.*)*/                                                    => quote_wrapper,
      /`(.*?)`/                                                                 => wrap('\1', :code),
      /\*\*(.+?)\*\*/                                                           => wrap('\1', :strong),
      /(?<![*\w])\*(?!\s)([^*\n]+?)(?<!\s)\*(?![*\w])/                          => wrap('\1', :strong),
      /(?<![_\w])_(?!\s)([^_\n]+?)(?<!\s)_(?![_\w])/                            => wrap('\1', :em),
      /~(.*?)~/                                                                 => wrap('\1', :del),
      /\[\[\s*([^\]]*?)\s*\]\]\((.*?)\)/                                        => color_wrapper,
      /\[\[\s*([^\]]*?)\s*\]\]/                                                 => color_wrapper,
      ARCANA_EMBED                                                              => arcana_embed_wrapper,
      /\[hicon:(\d+)\]/                                                         => hicon_id_wrapper,
      /\[ticon:(ti-[a-z0-9_-]+)\]/                                              => ticon_wrapper,
      /\[hicon (.*?)\]/                                                         => hicon_wrapper,
      /!\[(.*?)\]\((.*?)\)/                                                     => image_wrapper,
      /\[btn (.*?)\]\((.*?)\)/                                                  => wrap('\2', :a, href: '\1', class: "btn"),
      /\[(.*?)\]\((.*?)\)/                                                      => link_wrapper,
      /\[(\w\s)*\]/                                                             => internal_link_wrapper,
      /^(?: *\d+ ?[.)\-] +[^\n]*(?:\n|\z)(?:[ \t]*[*-] [^\n]*(?:\n|\z))*){2,}/m => ol_wrapper,
      /^( *[*-] (?:.*?(?:\n|\z)))+/m                                            => ul_wrapper,
      /^ *(\|([^\n]+?\|)+ *(\n|\z))+/m                                          => table_wrapper,
      /\n{3,}/m                                                                 => ->(match) {
        "\n\n" + ("</br>" * (match[0].length - 2))
      },
    )

    paragraphs!
    @text.gsub!(/\n/, tag.br) # Line breaks

    # linkify urls, but tokenize links and images so we don't double-link
    tokenize_tags(:a, :img)
    @text.gsub!(/\b(https?:\/\/[^\s\n\r<]+)\b/) { |_found|
      link = Regexp.last_match[1]
      wrap(
        link.split("?").first.gsub(/^(https?:\/\/)?(www\.)?/, "").gsub(/\/$/, "") || link, :a,
        href: link, target: :_blank
      )
    }

    untokenize! # Replace tokenized content

    @text.strip.html_safe
  end

  # Splits the text at blank lines, then each part again around the blocks in
  # it, so every run of plain lines is its own <p> and a block - a list, quote,
  # code, table, drawer, heading or rule - is never inside one, where the
  # browser would close the paragraph early and strand the lines after it.
  # Blocks are joined with nothing between them, since their margins are the
  # spacing. A single run of plain lines is left as it is, so a one-line title
  # or list item doesn't gain a paragraph's margins.
  def paragraphs!
    pieces = @text.split(/\n{2,}/).flat_map { |part|
      part.split(BLOCK).map { |piece| piece.gsub(/\A\n+|\n+\z/, "") }.reject(&:blank?)
    }
    return if pieces.one? && !block?(pieces.first)

    @text = pieces.map { |piece| block?(piece) ? piece : wrap(piece, :p) }.join
  end

  def block?(piece)
    piece.match?(/\A#{BLOCK}\z/)
  end

  # Runs on the raw text, before escaping, so each drawer's body can go through a
  # Markdown of its own: everything inside renders exactly as it would outside,
  # nested drawers included, and the finished drawer is tokenized so none of the
  # rules out here reach into it. Fenced code is skipped so a `+++` in a code
  # sample stays text, and a drawer that is never closed is left as written.
  def extract_drawers(text)
    lines = text.split("\n", -1)
    kept = []
    fenced = false
    index = 0
    while index < lines.length
      line = lines[index]
      fenced = !fenced if fence_toggle?(line)
      opener = drawer_opener(line) unless fenced
      close_at = opener && drawer_close_index(lines, index)
      if close_at
        kept << tokenize(drawer(opener, lines[(index + 1)...close_at].join("\n")))
        index = close_at + 1
      else
        kept << line
        index += 1
      end
    end
    kept.join("\n")
  end

  def drawer_opener(line)
    line.match(DRAWER_OPEN) unless line.match?(DRAWER_CLOSE)
  end

  # An odd count of ``` opens or closes a code block; ```x``` on one line does neither.
  def fence_toggle?(line)
    line.scan("```").size.odd?
  end

  def drawer_close_index(lines, opened_at)
    depth = 1
    fenced = false
    ((opened_at + 1)...lines.length).find { |index|
      line = lines[index]
      fenced = !fenced if fence_toggle?(line)
      next false if fenced

      depth += 1 if drawer_opener(line)
      depth -= 1 if line.match?(DRAWER_CLOSE)
      depth.zero?
    }
  end

  # With no title the browser labels the drawer "Details" on its own.
  def drawer(opener, body)
    title = opener[:title]
    summary = title && content_tag(:summary, nested(title).inner_html)
    content_tag(:details, class: "md-drawer", open: opener[:expanded].present?) {
      safe_join([summary, nested(body).to_html].compact)
    }
  end

  def nested(text)
    self.class.new(text, user: @user, embeds: @embeds)
  end

  def replace(replacements)
    replacements.each do |pattern, replacement|
      if replacement.is_a?(Proc)
        @text.gsub!(pattern) { |_found| replacement.call(Regexp.last_match) }
      else
        @text.gsub!(pattern, replacement)
      end
    end
  end

  def wrap(content, tag, **opts, &block)
    text = block.call(content.to_s) if block_given?
    text ||= content.join if content.is_a?(::Array)
    text ||= content.to_s
    content_tag(tag, text.html_safe, opts)
  end

  # Calls block with matching content and pair data
  # Expects the return to be the new data to input in place
  def replace_wrap(wrapper, tag=nil, **opts, &block)
    return replace_wrap(wrapper.to_h, content, &block) if wrapper.is_a?(::Array)
    return replace_wrap({ wrapper => wrapper }, content, &block) unless wrapper.is_a?(::Hash)

    wrapper.each do |pair_open, pair_close|
      last_idx = -1
      loop do
        pair_data = find_unescaped_pair(@text, pair_open, pair_close, after: last_idx)
        break if pair_data.nil?

        internal_range = ((pair_data[:start_idx_end] + 1)...pair_data[:end_idx_start])
        external_range = (pair_data[:start_idx_start]..pair_data[:end_idx_end])

        if tag.present?
          # Removes wrapping pair
          @text[external_range] = content_tag(tag, pair_data[:content], opts)
        elsif block_given?
          @text[external_range] = block.call(pair_data[:content], pair_data)
        end
        last_idx = pair_data[:end_idx_end]
      end
    end
    @text
  end

  # returns [start_index, full_match]
  def find_unescaped_pair(str, pair_open, pair_close=nil, after: -1)
    pair_close ||= pair_open

    first_idx_start, first_idx_end, first_match = find_unescaped_index(
      str, pair_open,
      after: after
    )&.values
    return if first_idx_start.nil?

    next_idx_start, next_idx_end, last_match = find_unescaped_index(
      str, pair_close,
      after: first_idx_start
    )&.values
    return if next_idx_start.nil?

    {
      start_idx_start: first_idx_start,
      start_idx_end:   first_idx_end,
      first_match:     first_match,
      wrap_begin:      str[first_idx_start..first_idx_end],
      content:         str[(first_idx_end + 1)...next_idx_start],
      wrap_end:        str[next_idx_start..next_idx_end],
      last_match:      last_match,
      end_idx_start:   next_idx_start,
      end_idx_end:     next_idx_end,
    }
  end

  # returns [start_index, end_index]
  def find_unescaped_index(str, char, after: -1)
    # if regex, don't escape
    str.enum_for(:scan, /(?:#{char.is_a?(String) ? Regexp.escape(char) : char})/m).find { |_m|
      idx = Regexp.last_match.begin(0)
      next unless idx > after

      escapes = str[...idx][/\\*\z/].length
      if escapes.even?
        return {
          start_idx: idx,
          end_idx:   idx + Regexp.last_match.to_s.length - 1,
          match:     Regexp.last_match,
        }
      end
    }
  end

  # Rendered as an empty block that the browser fills once the page is up, so a
  # slow spell never holds up the page and a page with no embeds runs nothing.
  # The query was HTML-escaped with the rest of the text; the tag escapes it again.
  def arcana_embed_wrapper
    ->(match) {
      next match[0] unless @embeds

      query = CGI.unescapeHTML(match[2].to_s)
      src = "/arcana/scrolls/#{match[1]}.json"
      src += "?#{query}" if query.present?
      tokenize(wrap(nil, :div, class: "md-arcana", data: { arcana_src: src }))
    }
  end

  # A path on this site opens in place, so moving between pages keeps one tab;
  # anything else opens in a new one.
  def link_wrapper
    ->(match) {
      href = match[2]
      target = (:_blank unless href.match?(%r{\A/(?!/)}))
      wrap(match[1], :a, href: href.html_safe, target: target)
    }
  end

  def hicon_wrapper
    ->(match) {
      name = match[1]
      icon = HouseholdIcon.lookup(@user, name)
      next "❌" if icon.nil?

      wrap(nil, :img, src: icon.image_data, alt: name, class: "hicon")
    }
  end

  # `[hicon:ID]` — id-scoped variant inserted by the emoji autocomplete /
  # icon picker. Household-scoped so a stray id from another household
  # renders ❌ rather than leaking someone else's icon.
  def hicon_id_wrapper
    ->(match) {
      id = match[1]
      next "❌" if @user.nil?

      household = @user.chore_household
      icon = household&.icons&.find_by(id: id)
      next "❌" if icon.nil?

      wrap(nil, :img, src: icon.image_data, alt: icon.name, class: "hicon")
    }
  end

  # `[ticon:ti-broom]` — Tabler icon inserted by the emoji autocomplete.
  # Regex already whitelists the `ti-` prefix + `[a-z0-9-]` so no class
  # injection.
  def ticon_wrapper
    ->(match) { wrap(nil, :i, class: "ti #{match[1]}") }
  end

  # A cap rather than a size, so a small image is never stretched and a big one
  # still shrinks to fit a narrow screen. The captures are already escaped.
  def image_wrapper
    ->(match) {
      alt = match[1]
      size = alt.match(IMAGE_SIZE)
      size = nil unless size && (size[:width] || size[:height])
      style = size && [
        size[:width] && "max-width: min(#{css_length(size[:width])}, 100%);",
        size[:height] && "max-height: #{css_length(size[:height])};",
      ].compact.join(" ")
      alt = size[:alt] if size
      wrap(nil, :img, src: match[2].html_safe, alt: alt.html_safe, class: "md-img", style: style)
    }
  end

  def css_length(value)
    value.match?(/\d\z/) ? "#{value}px" : value
  end

  def color_wrapper
    ->(match) {
      color = match[1]
      # `[[#f80]]()` with nothing in the parens is a swatch: the color alone.
      next wrap(nil, :color, class: "md-swatch", style: "background-color: #{color};") if match[2] == ""

      content = match[2].presence || match[1]
      contrast = ColorGenerator.contrast_text_color_on_background(color) # Must be hex

      wrap(content, :color, style: "background-color: #{color}; color: #{contrast};")
    }
  end

  # A run of `>` lines is ONE quote, and a soft wrap inside it is a space. A
  # written answer carried into a brief is wrapped at the width of the file it
  # was copied out of, and rendering each of those lines as its own quote broke
  # one paragraph into stacked blocks with a gap between every two display
  # lines. The blank `>` line is the only break the writer meant, so it is the
  # only one that survives.
  def quote_wrapper
    ->(match) {
      said = match[0].split("\n").map { |line| line.sub(/\A&gt;[ \t]?/, "").strip }
      parts = said.chunk(&:empty?).reject(&:first).map { |_empty, group| group.join(" ") }
      tokenize(wrap(parts.join(tag.br + tag.br).html_safe, :blockquote))
    }
  end

  def code_block_wrapper
    ->(match) {
      language = match[:language].presence
      text = match[:content]
      case language&.to_sym
      when :csv
        begin
          csv = CSV.parse(text.strip).map { |row|
            wrap(row.map { |cell| wrap(cell.to_s.strip, :td) }, :tr)
          }
          tokenize(wrap(csv, :table))
        rescue CSV::MalformedCSVError
          tokenize(wrap(text.html_safe, :codeblock, data: { language: :csv }))
        end
      else
        tokenize(wrap(text.html_safe, :codeblock, data: { language: language }))
      end
    }
  end

  def ol_wrapper
    ->(match) {
      items = []
      match[0].split("\n").each do |line|
        if line.match?(/^\s*\d+ ?[.)\-] +/)
          items << { text: line[/^\s*\d+ ?[.)\-] +(.*?)$/, 1], subs: [] }
        elsif line.match?(/^\s*[*-] /) && items.any?
          items.last[:subs] << line[/^\s*[*-] (.*?)$/, 1]
        end
      end
      lis = items.map { |item|
        inner = item[:text]
        inner += wrap(item[:subs].map { |s| wrap(s, :li) }, :ul) if item[:subs].any?
        wrap(inner, :li)
      }
      tokenize(wrap(lis, :ol))
    }
  end

  def ul_wrapper
    ->(match) {
      content = match[0]
      lines = content.split("\n").map { |li| wrap(li[/^\s*[*-] (.*?)$/, 1] || li, :li) }
      tokenize(wrap(lines, :ul))
    }
  end

  def internal_link_wrapper
    ->(match) {
      next match[0] if @user.blank?

      name = match[0].strip
      page = @user.pages.ilike(name: name).take
      next match[0] if page.nil?

      wrap(page.name, :a, href: page_path(page))
    }
  end

  def table_wrapper
    ->(match) {
      raw_rows = match[0].strip.split(/\s*\n\s*/)
      has_header = raw_rows.length > 1 && raw_rows[1].match?(/^\s*\|[\s\-:|]+\|\s*$/)

      rows = raw_rows.each_with_index.filter_map { |row, idx|
        # Skip separator row
        next if has_header && idx == 1

        row = row[/^\s*\|(.*?)\|\s*$/, 1] || row
        cell_tag = has_header && idx.zero? ? :th : :td
        cells = row.split(/\|/).map { |cell| wrap(cell.to_s.strip.html_safe, cell_tag) }
        wrap(cells, :tr)
      }
      tokenize(wrap(rows, :table))
    }
  end

  def rsub(pattern, replacement)
    @text.sub!(pattern, replacement) while @text.match?(pattern)
  end

  def tokenize(content)
    generate_token.tap { |token| @tokens[token] = content }
  end

  def untokenize!
    @tokens.each { |token, content| @text.gsub!(token, content) }
  end

  def tokenize_tags(*tags)
    tags.each do |tag|
      @text.gsub!(/((?:<p>)?<#{tag}[^<]*?<\/#{tag}>(?:<\/p>)?)/) { |found| tokenize(found) }
    end
  end

  def generate_token
    loop do
      token = SecureRandom.hex(4)
      return "%%#{token}%%" unless @raw.include?(token)
    end
  end
end

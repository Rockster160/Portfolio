# Plain prompts on the server's own OpenAI key, for the site's own plumbing.
# Anything a person sets up runs through Arcana's Oracle.connection and OracleRequest on
# their key instead.
module ChatGPT
  module_function

  def client
    @client ||= ::OpenAI::Client.new(log_errors: true)
  end

  def ask(str)
    response = client.chat(
      parameters: {
        model:    OracleRequest::MODEL,
        messages: [{ role: "user", content: str }],
      },
    )
    response.dig("choices", 0, "message", "content")
  end

  # Batch-cleans an array of product titles in a single GPT call. Returns an
  # array of the same length as `titles`; entries are nil where the model
  # didn't produce a usable line (caller should fall back per-index).
  def short_names_from_orders(titles)
    titles = Array(titles).map(&:to_s)
    return [] if titles.empty?

    numbered = titles.each_with_index.map { |t, i| "#{i + 1}. #{t}" }.join("\n")
    prompt = (
      "I've placed an online order with multiple items. For each title below, " \
        "return a short item name (max 20 characters). Remove all brand information, " \
        "sizing data, pack counts, colors, and any other modifiers - keep just the " \
        "essential item name, since I already know what I ordered. " \
        "Return ONE NAME PER LINE in the same order as the inputs below, with no " \
        "numbering, no quotes, and no commentary.\n\n#{numbered}"
    )

    response = ask(prompt).to_s
    cleaned = response.split("\n").filter_map { |line|
      stripped = line.sub(/\A\s*\d+[.)]\s*/, "").strip
      stripped.empty? ? nil : stripped.gsub(/\bfilament\b/i, "Ink").squish
    }

    Array.new(titles.size) { |i| cleaned[i] }
  end
end

class Incantation::Talk < Incantation::Action
  def attempt
    # if combine.match?(/\b(good morning|afternoon|evening)/)
    #   Find the weather, summarize events (ignore morning work meetings?)
    if @msg.match?(/\?$/) || @msg.match?(/\b(you there|you up|what'?s? ?up|you alive)/i)
      ::Parsing::Text.im_here_response
    elsif @msg.blank? || @msg.match?(/\b(hello|hey|hi|you there|you up|good evening|good night|good morning|afternoon)/i)
      ::Parsing::Text.im_here
    elsif @msg.match?(/\b(thank)/i)
      ::Parsing::Text.appreciate
    else
      "I don't know how to #{::Parsing::Text.rephrase(@msg)}, sir."
    end
  end

  # def complete
  # ["Check", "Will do, sir.", "As you wish.", "Yes, sir."]
  # end
end

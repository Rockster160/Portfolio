# Might be special/not an integration
class Incantation::Sms < Incantation::Action
  def self.reserved_words
    [:text, :remind, :message, :msg, :sms, :txt, :tell, :ping]
  end

  def attempt
    return unless valid_words?
    raise Incantation::Error.not_allowed unless @user&.admin?

    parse_text_words

    @user.default_list.add_items(name: @args) if @rx.match_any_words?(@msg, :remind)

    if @rx.match_any_words?(@msg, :remind, :ping, :tell)
      ::WebPushNotifications.send_to(@user, { title: @args })
      "Sending you a ping saying: #{@args}"
    else
      ::SmsWorker.perform_async(::Incantation::MY_NUMBER, @args)
      "Sending you a text saying: #{@args}"
    end
  end

  def valid_words?
    return false if @rx.match_any_words?(@msg, @current_reserved_words)

    @rx.match_any_words?(@msg, sms_words)
  end

  def parse_text_words
    @args = @msg.gsub(/#{pre_words}* ?#{sms_words} ?#{post_words}*/i, "")
    @args = @args.squish.sub(/\A["\u201C\u201D](.*)["\u201C\u201D]\z/m, '\1').presence&.tap { |words| words[0] = words[0]&.upcase }
    @parse_text_words ||= "You asked me to text you, sir."
  end

  def sms_words
    @rx.words(
      *self.class.reserved_words,
      suffix: "s?",
    )
  end

  def pre_words
    @rx.words(
      :send,
      :shoot,
      :tell,
      :me,
      :later,
      :a,
      :text,
      :which,
      :that,
      :says,
      :saying,
      :txt,
      :sms,
      :ping,
      :to,
      :me,
      prefix: " ?",
      suffix: "?",
    )
  end

  def post_words
    @rx.words(
      :to,
      :that,
      :which,
      :me,
      :saying,
      :says,
      prefix: " ?",
      suffix: "?",
    )
  end
end

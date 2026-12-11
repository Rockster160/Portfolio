class ReceiveEmailWorker
  include ::Memoizable, Sidekiq::Worker

  def perform(bucket, object_key, invoke=true)
    @bucket = bucket
    @object_key = object_key

    ::ActiveRecord::Base.transaction do
      @email = user.emails.find_by(mail_id: mail_id, timestamp: mail.date)
      @email ||= user.emails.create!(
        mail_id:            mail_id,
        timestamp:          mail.date,
        direction:          :inbound,
        inbound_mailboxes:  internal_mailboxes,
        outbound_mailboxes: external_mailboxes,
        subject:            mail.subject,
        blurb:              parser.condensed_text.first(500),
        has_attachments:    mail.has_attachments?,
      ).tap { |created_email|
        warn_blank_message_id(created_email) if mail.message_id.blank?
      }

      @email.mail_blob.attach(stored_blob) if @email.mail_blob.blank?
    end

    # Before the invocation, and regardless of it: an invite is a time to be
    # somewhere, and a spell that archives the mail it came in should not also
    # take the meeting off the day. Idempotent on the invite's own UID, so a
    # re-ingest of the same message lands on the row it already wrote.
    ::Emails::InviteSync.call(@email, parser: parser)

    return unless invoke

    # Whatever happens to the email after this, it's news about an order, so
    # the Mini reads the order's page (AmazonOrderRead).
    ::AmazonReadWorker.perform_async(amazon_order_ids) if amazon_order_email?

    # TODO: If using UUID, should specifically invoke ONLY that Spell with the email as input.
    spells = ::Arcana.invoke(user, :email, @email)
    return if spells.any?(&:counterspelled?)

    @email.reload # Since Arcana updates them out of scope
    return if @email.archived? # Spell might have archived this. No need to do further logic if so.

    # TODO: Remove the below- these should be taken care of via spells, including the Slack notifier
    if amazon_update?
      parse_amazon && @email.archive! # Auto archive Amazon emails
    elsif amazon_cancellation?
      @email.archive! # The Mini's read of the order marks the item cancelled
    elsif usps_update?
      parse_usps && @email.archive! # Auto archive parsed USPS tracking emails
    end

    return if @email.archived?

    # Behind its own job: this is a model call, and the ingest path has an S3
    # download and an invocation sitting in front of it already.
    ::JobMailTriageWorker.perform_async(@email.id)
    notify_slack
  end

  def amazon_update?
    [
      "auto-confirm@amazon.com",
      "order-update@amazon.com",
      "shipment-tracking@amazon.com",
    ].intersect?(external_addresses)
  end

  def parse_amazon
    ::AmazonEmailParser.parse(@email)
  end

  def amazon_order_email?
    return false if amazon_order_ids.empty?

    external_addresses.any? { |address| address.to_s.match?(/@amazon\.com\z/i) }
  end

  # "Item canceled for your Amazon.com order #111-…", from no-reply@amazon.com.
  def amazon_cancellation?
    amazon_order_email? && @email.subject.to_s.match?(/\bcancell?ed\b/i)
  end

  💾(:amazon_order_ids) { ::AmazonOrderRead.order_ids_in(@email.subject, parser.condensed_text) }

  # USPS tracking emails arrive from a usps.com sender when auto-forwarded (Gmail
  # preserves the original From), or — for a manual forward that rewrites From —
  # are recognized by the distinctive USPS tracking subject shape. NOTE: verify
  # the real sender address once the first forwarded USPS email lands in prod and
  # tighten this gate if needed.
  def usps_update?
    return true if external_addresses.any? { |a| a.to_s.downcase.include?("usps.com") }

    subj = mail.subject.to_s
    subj.match?(/USPS.*(?:Expected Delivery|out for delivery|delivered)/i) ||
      subj.match?(/Daily Digest/i) # Informed-Delivery digest (manual forward loses the usps.com sender)
  end

  def parse_usps
    ::UspsEmailParser.parse(@email)
  end

  # A mail with no Message-ID is named after the stored object it came from, so
  # a retry of the same delivery finds the row the first attempt wrote instead
  # of saving another copy.
  💾(:mail_id) {
    mail.message_id.presence || "no-message-id-#{::Digest::SHA256.hexdigest(@object_key).first(8)}"
  }
  💾(:content) { ::FileStorage.download(@object_key, bucket: @bucket) }
  💾(:mail) { ::Mail.new(content) }
  💾(:parser) { ::Emails::ParseMail.call(mail) }
  💾(:text_content) { parser.text_part }
  💾(:internal_mailboxes) { parser.to }
  💾(:external_mailboxes) { parser.from }
  💾(:internal_addresses) { internal_mailboxes.pluck(:address) }
  💾(:external_addresses) { external_mailboxes.pluck(:address) }
  💾(:stored_blob) {
    blob = ::ActiveStorage::Blob.find_by(key: @object_key)
    next blob if blob.present?

    checksum = ::Base64.encode64(::Digest::MD5.digest(content)).strip
    byte_size = content.bytesize
    filename = "email-#{SecureRandom.hex(4)}.eml"

    ::ActiveStorage::Blob.create_before_direct_upload!(
      filename:     filename,
      byte_size:    byte_size,
      checksum:     checksum,
      content_type: "message/rfc822",
      key:          @object_key,
      service_name: :s3_emails,
    )
  }
  💾(:user) {
    matching_user_id.present? ? ::User.find(matching_user_id) : ::User.me
  }
  💾(:matching_user_id) {
    internal_addresses.find { |address|
      personal, domain = address.split("@", 2)
      personal, ext = personal.split("+", 2)
      next unless domain.in?(::Email.registered_domains)

      user_id = ::User.ilike(username: personal).take&.id
      user_id ||= ::Spell.find_by(uuid: ext)&.user_id if ::Parsing::Regex.uuid?(ext)
      user_id ||= ::Spell.find_by(uuid: personal)&.user_id if ::Parsing::Regex.uuid?(personal)
      break user_id if user_id.present?
    }
  }

  def show_mailboxes(mailboxes)
    ::Emails::Normalizer.addresses_from_meta(mailboxes).then { |addresses|
      addresses.size == 1 ? addresses.first : "[#{addresses.join(" | ")}]"
    }
  end

  def notify_slack
    clean_text = text_content.to_s.gsub(/\n{3,}/, "\n\n")
    clean_text = clean_text.gsub(/[^\s]{30,}/, "blahblah")
    clean_text = clean_text.gsub(/(blahblah ?){2,}/, "blahblah")

    message_parts = []
    message_parts << "*#{show_mailboxes(internal_mailboxes)} received email from #{show_mailboxes(external_mailboxes)}*"
    message_parts << "_#{@email.subject}_"
    message_parts << "<#{Rails.application.routes.url_helpers.email_url(id: @email.id)}|Click here to view.>"
    message_parts << ">>> #{clean_text.truncate(2000)}"
    SlackNotifier.notify(
      message_parts.join("\n"), channel: "#portfolio", username: "Mail-Bot",
      icon_emoji: ":mailbox:"
    )
  end

  def warn_blank_message_id(email)
    desc = (
      if email&.persisted?
        [
          "*<https://ardesian.com/emails/#{email.id}|Email##{email.id}>*",
          "> #{email.subject}",
        ].join("\n")
      else
        [
          "*Failed to create!*",
          *email&.errors&.full_messages,
        ].join("\n * ")
      end
    )
    SlackNotifier.notify(
      desc + "\n" \
             "Message ID blank! `[#{mail.message_id.class}](#{mail.message_id.inspect})`\n" \
             "```ReceiveEmailWorker.new.perform(\"#{@bucket}\", \"#{@object_key}\")```",
    )
  end
end

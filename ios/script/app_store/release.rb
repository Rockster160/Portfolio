require "digest"
require_relative "build"

module AppStore
  # bin/release: a version to App Review and the store. Picks the version,
  # takes a build already on TestFlight (or makes one), fills in what the store
  # listing and App Review need, asking for what only a person knows, pauses on
  # what only the website can do, and submits.
  class Release < Flow
    # appVersionState, by what the script can do with a version in it.
    EDITABLE = %w[
      PREPARE_FOR_SUBMISSION
      READY_FOR_REVIEW
      DEVELOPER_REJECTED
      REJECTED
      METADATA_REJECTED
      INVALID_BINARY
    ].freeze
    LIVE = %w[READY_FOR_DISTRIBUTION READY_FOR_SALE].freeze
    WITH_APPLE = %w[
      WAITING_FOR_REVIEW
      IN_REVIEW
      ACCEPTED
      PENDING_APPLE_RELEASE
      PROCESSING_FOR_DISTRIBUTION
      WAITING_FOR_EXPORT_COMPLIANCE
    ].freeze
    AWAITING_RELEASE = "PENDING_DEVELOPER_RELEASE".freeze
    # The screenshot sizes the store requires: 6.9 inch iPhone always, 13 inch iPad when the app
    # runs on iPad. Each is a display type with the pixel sizes it takes and where it's made.
    SCREENSHOTS = {
      APP_IPHONE_67:         {
        name:      "6.9 inch iPhone",
        sizes:     [[1320, 2868], [1290, 2796], [1260, 2736]],
        simulator: "iPhone 18 Pro Max",
        website:   "iPhone, 6.9\" Display",
      },
      APP_IPAD_PRO_3GEN_129: {
        name:      "13 inch iPad",
        sizes:     [[2064, 2752], [2048, 2732]],
        simulator: "iPad Pro 13-inch",
        website:   "iPad, 13\" Display",
      },
    }.freeze
    # China mainland asks a new app for a security assessment and an AI-generated content
    # declaration, which the API can't answer. Apple's refusal doesn't say they're China's.
    COMPLIANCE_BLOCK = "unfulfilled compliance requirement".freeze
    CHINA_HINT = <<~TEXT.freeze
      The compliance requirement is China mainland's: under Pricing and Availability, take China
      mainland out of the countries and regions, unless the app is meant to be sold there.
    TEXT
    # Set on their own, not by answering the age rating questions.
    AGE_RATING_EXTRAS = %i[
      kidsAgeBand
      ageRatingOverride
      ageRatingOverrideV2
      koreaAgeRatingOverride
      gracRatingClassificationNumber
      developerAgeRatingInfoUrl
    ].freeze
    UNLISTED = "https://developer.apple.com/support/unlisted-app-distribution/".freeze
    # Waiting is the default: an unlisted app has to wait for Apple to agree to that before it
    # goes out, or it's released to everyone.
    RELEASES = [
      ["Wait for me to release it", "MANUAL"],
      ["Release it on the store right away", "AFTER_APPROVAL"],
    ].freeze
    # Apple declines an unlisted request unless the submission's review notes ask for it.
    UNLISTED_NOTE = "This app is intended for unlisted distribution.".freeze
    REVIEW_FIELDS = [
      [:contactFirstName, "Contact first name"],
      [:contactLastName, "Contact last name"],
      [:contactPhone, "Contact phone (+1 555 555 5555)"],
      [:contactEmail, "Contact email"],
      [:demoAccountName, "Demo account email"],
      [:demoAccountPassword, "Demo account password"],
      [:notes, "Notes for the reviewer"],
    ].freeze

    def run
      title("#{config.name} to the App Store")
      versions = connect.list("/v1/apps/#{app[:id]}/appStoreVersions", { "filter[platform]": :IOS })
      return if with_apple?(versions)

      live = versions.find { |version| LIVE.include?(state(version)) }
      editable = versions.find { |version| EDITABLE.include?(state(version)) }
      number = pick_version(live, editable)
      build = pick_build(number)
      version = store_version(editable, number)
      attach(version, build)
      listing(version, first: live.nil?)
      app_information
      screenshots(version)
      review_details(version, versions)
      once_on_the_website
      submit(version, build)
      unlisted_request if config.unlisted
    end

    private

    def state(version)
      version.dig(:attributes, :appVersionState) || version.dig(:attributes, :appStoreState)
    end

    def version_string(version) = version.dig(:attributes, :versionString)
    def version_page = website("the version being prepared", "distribution/ios/version/inflight")
    def link(...) = Connect.link(...)

    # A version already with Apple: released here when it waits on that, or reported.
    def with_apple?(versions)
      waiting = versions.find { |version| state(version) == AWAITING_RELEASE }
      if waiting
        step("#{version_string(waiting)} is approved")
        if yes?("Release it on the store now?")
          connect.create(:appStoreVersionReleaseRequests, {}, appStoreVersion: link(waiting))
          done("Released; it reaches the store within a few hours")
          hand_out_link(waiting)
        end
        return true
      end
      return true if newly_live?(versions)

      busy = versions.find { |version| WITH_APPLE.include?(state(version)) }
      return false unless busy

      step("#{version_string(busy)} is with Apple: #{state(busy).downcase.tr("_", " ")}")
      say(version_page.last)
      true
    end

    # The store's link takes TestFlight's place in the site's invites and welcome page, and
    # TestFlight ending its build no longer matters.
    def hand_out_link(version)
      tell_site(:expiry, released: true)
      shown = "https://apps.apple.com/app/id#{app[:id]}"
      give_site_link(ask("The link to hand out (App Store Connect shows it)", default: shown))
      save(handed_out: version[:id])
    end

    # A version Apple released by itself once approved hasn't handed the site its link yet.
    def newly_live?(versions)
      live = versions.find { |version| LIVE.include?(state(version)) }
      return false if live.nil? || settings[:handed_out] == live[:id]

      step("#{version_string(live)} is on the store")
      hand_out_link(live)
      true
    end

    def pick_version(live, editable)
      step("Version")
      live_number = live && version_string(live)
      say("Live on the store: #{live_number}") if live
      suggested = editable ? version_string(editable) : marketing_version
      suggested = bump(live_number) if live && !newer?(suggested, live_number)
      number = loop do
        answer = ask("Version people see", default: suggested)
        shaped = answer.match?(/\A\d+(\.\d+){0,2}\z/)
        break answer if shaped && (live.nil? || newer?(answer, live_number))

        warn("A version is numbers like 1.2 or 1.2.3, higher than the live one")
      end
      return number if number == marketing_version

      self.marketing_version = number
      warn("project.yml now says #{number}; ship that change so the next build carries it")
      number
    end

    def newer?(version, than) = Gem::Version.new(version) > Gem::Version.new(than)

    def bump(version)
      parts = version.split(".").map(&:to_i)
      parts << 0 if parts.size < 2
      parts[1] += 1
      parts[0..1].join(".")
    end

    # A build of this version already on TestFlight, or a new one.
    def pick_build(number)
      builder = Build.new(self)
      tested = builder.recent(
        "filter[preReleaseVersion.version]": number,
        "filter[processingState]":           "PROCESSING,VALID",
        "filter[expired]":                   false,
      ).first
      if tested
        attributes = tested[:attributes]
        step("Build")
        say("#{number} (#{attributes[:version]}), uploaded #{ago(attributes[:uploadedDate])}")
        if yes?("Send this build, the one on TestFlight?")
          return builder.processed(attributes[:version], number)
        end
      end
      builder.processed(builder.make, number)
    end

    def store_version(editable, number)
      unless editable
        attributes = { platform: :IOS, versionString: number }
        return connect.create(:appStoreVersions, attributes, app: link(app))
      end
      return editable if version_string(editable) == number

      connect.update(:appStoreVersions, editable[:id], { versionString: number })
    end

    def attach(version, build)
      connect.update(:appStoreVersions, version[:id], {}, build: link(build))
      done("#{version_string(version)} takes build #{build.dig(:attributes, :version)}")
    end

    # [field, question, default] of the listing's words asked once.
    def listing_questions
      [
        [:description, "Description", config.description],
        [:keywords, "Keywords", config.keywords],
        [:supportUrl, "Support URL", config.support_url],
      ]
    end

    def english(records)
      records.find { |record| record.dig(:attributes, :locale) == "en-US" } || records.first
    end

    def localization(version)
      english(connect.list("/v1/appStoreVersions/#{version[:id]}/appStoreVersionLocalizations"))
    end

    # The store page's words. Set ones are kept; What's New is asked on every update.
    def listing(version, first:)
      step("Store listing")
      entry = localization(version)
      current = entry[:attributes]
      changes = {}
      listing_questions.each do |field, question, default|
        changes[field] = ask(question, default: default) if current[field].to_s.empty?
      end
      unless first
        say("The store shows this under What's New for this version.")
        suggested = current[:whatsNew] || changes_since(:released_through) || config.update_note
        changes[:whatsNew] = ask("What's New", default: suggested)
      end
      connect.update(:appStoreVersionLocalizations, entry[:id], changes) unless changes.empty?
      copyright(version)
      done("Listing filled in")
    end

    def copyright(version)
      return unless version.dig(:attributes, :copyright).to_s.empty?

      owner = ask("Copyright, shown on the store page", default: "#{Time.now.year} Ardesian")
      connect.update(:appStoreVersions, version[:id], { copyright: owner })
    end

    def app_information
      step("App information")
      info = connect.list("/v1/apps/#{app[:id]}/appInfos").find { |found|
        EDITABLE.include?(found.dig(:attributes, :state) || found.dig(:attributes, :appStoreState))
      }
      return warn("No app information open for changes") unless info

      privacy_policy(info)
      category(info)
      content_rights
      age_rating(info)
    end

    def privacy_policy(info)
      entry = english(connect.list("/v1/appInfos/#{info[:id]}/appInfoLocalizations"))
      if entry.dig(:attributes, :privacyPolicyUrl).to_s.empty?
        url = ask("Privacy policy URL", default: config.privacy_url)
        connect.update(:appInfoLocalizations, entry[:id], { privacyPolicyUrl: url })
      end
      done("Privacy policy URL set")
    end

    def category(info)
      if connect.record("/v1/appInfos/#{info[:id]}/primaryCategory").nil?
        picked = choose("Store category", config.categories)
        connect.update(:appInfos, info[:id], {}, primaryCategory: link(:appCategories, picked))
      end
      done("Category set")
    end

    def content_rights
      if app.dig(:attributes, :contentRightsDeclaration).nil?
        say(config.third_party_hint) if config.third_party_hint
        say("Third-party content is what someone else owns: licensed articles, photos, music or")
        say("data feeds. What people make in the app themselves doesn't count.")
        question = "Does #{config.name} show third-party content?"
        uses = yes?(question, default: false)
        declared = uses ? :USES_THIRD_PARTY_CONTENT : :DOES_NOT_USE_THIRD_PARTY_CONTENT
        connect.update(:apps, app[:id], { contentRightsDeclaration: declared })
      end
      done("Content rights declared")
    end

    # Its questions change as Apple adds them, so they are answered on the website.
    def age_rating(info)
      loop do
        rating = connect.record("/v1/appInfos/#{info[:id]}/ageRatingDeclaration")
        answers = rating&.dig(:attributes).to_h.except(*AGE_RATING_EXTRAS)
        break done("Age rating answered") unless answers.values.compact.empty?

        warn("The age rating hasn't been answered")
        pause(config.age_rating_steps, page: website("App Information", "distribution/info"))
      end
    end

    def screenshots(version)
      entry = localization(version)
      types = config.ipad ? SCREENSHOTS.keys : SCREENSHOTS.keys.first(1)
      types.each { |type| screenshots_of(entry, type) }
    end

    def screenshots_of(entry, type)
      screen = SCREENSHOTS[type]
      step("Screenshots (#{screen[:name]})")
      loop do
        set = screenshot_set(entry, type)
        count = set ? connect.list("/v1/appScreenshotSets/#{set[:id]}/appScreenshots").size : 0
        break done("#{count} screenshots") if count.positive?

        sizes = screen[:sizes].map { |size| size.join(" x ") }.join(", ")
        say("The store needs 3 to 10, #{sizes}:")
        say("run the app on the #{screen[:simulator]} simulator, signed in to the demo account,")
        say("and press Cmd-S on each screen to save it to the Desktop.")
        folder = ask("A folder of them (Enter to add them on the website)", required: false)
        if folder.empty?
          pause(
            [
              "Scroll to Previews and Screenshots, #{screen[:website]}.",
              "Drag the screenshots in, then click Save at the top right.",
            ],
            page: version_page,
          )
        else
          upload_screenshots(entry, set, dragged(folder), type)
        end
      end
    end

    def screenshot_set(entry, type)
      sets = connect.list("/v1/appStoreVersionLocalizations/#{entry[:id]}/appScreenshotSets")
      sets.find { |set| set.dig(:attributes, :screenshotDisplayType) == type.to_s }
    end

    def upload_screenshots(entry, set, folder, type)
      files = Dir.glob(File.join(folder, "*.{png,PNG,jpg,jpeg}"))
      files = files.sort.select { |file| screenshot_size?(file, type) }.first(10)
      return warn("No screenshots of those sizes in #{folder}") if files.empty?

      set ||= connect.create(
        :appScreenshotSets,
        { screenshotDisplayType: type },
        appStoreVersionLocalization: link(entry),
      )
      files.each { |file| upload_screenshot(set, file) }
    end

    def screenshot_size?(file, type)
      command = ["sips", "-g", "pixelWidth", "-g", "pixelHeight", file]
      output = IO.popen(command, err: File::NULL, &:read)
      size = [output[/pixelWidth: (\d+)/, 1].to_i, output[/pixelHeight: (\d+)/, 1].to_i]
      screen = SCREENSHOTS[type]
      fits = screen[:sizes].any? { |allowed| [allowed, allowed.reverse].include?(size) }
      return true if fits

      warn("#{File.basename(file)} is #{size.join(" x ")}, not a #{screen[:name]} size: left out")
      false
    end

    def upload_screenshot(set, file)
      bytes = File.binread(file)
      shot = connect.create(
        :appScreenshots,
        { fileName: File.basename(file), fileSize: bytes.bytesize },
        appScreenshotSet: link(set),
      )
      shot.dig(:attributes, :uploadOperations).each { |operation| connect.upload(operation, bytes) }
      checksum = Digest::MD5.hexdigest(bytes)
      connect.update(:appScreenshots, shot[:id], { uploaded: true, sourceFileChecksum: checksum })
      done("Uploaded #{File.basename(file)}")
    end

    # The person Apple calls and the account its reviewer signs in with, carried
    # over from the last version that had them.
    def review_details(version, versions)
      step("App Review")
      detail = connect.record("/v1/appStoreVersions/#{version[:id]}/appStoreReviewDetail")
      saved = (detail&.dig(:attributes) || {}).compact
      known = earlier_review_details(version, versions).merge(saved)
      say("Apple's reviewer signs in with a demo account: realistic data, no real clients,")
      say("and no authenticator code. The contact is who Apple calls with questions.")
      attributes = REVIEW_FIELDS.to_h { |field, question|
        default = field == :notes ? known[:notes] || config.review_notes : known[field]
        [field, ask(question, default: default, secret: field == :demoAccountPassword)]
      }
      attributes[:demoAccountRequired] = true
      notes = attributes[:notes].to_s.sub(UNLISTED_NOTE, "").strip
      attributes[:notes] = config.unlisted ? "#{notes} #{UNLISTED_NOTE}".strip : notes
      if detail
        connect.update(:appStoreReviewDetails, detail[:id], attributes)
      else
        connect.create(:appStoreReviewDetails, attributes, appStoreVersion: link(version))
      end
      done("Review details saved")
    end

    def earlier_review_details(version, versions)
      versions.each do |other|
        next if other[:id] == version[:id]

        found = connect.record("/v1/appStoreVersions/#{other[:id]}/appStoreReviewDetail")
        return found[:attributes].compact if found&.dig(:attributes, :contactEmail)
      end
      {}
    end

    # What the API can't reach, done once on the website and remembered on this Mac.
    def once_on_the_website
      privacy = website("App Privacy", "distribution/privacy")
      website_step(:app_privacy, config.app_privacy_steps, privacy)
      website_step(
        :pricing,
        [
          "Under Price Schedule, click Add Pricing: United States, Free ($0.00).",
          "Under App Availability, choose the countries (United States), then Save.",
        ],
        website("Pricing and Availability", "distribution/pricing"),
      )
    end

    # Only once a version is with App Review: Apple declines a request made any sooner.
    def unlisted_request
      website_step(
        :unlisted,
        [
          "Sign in with the same Apple Account, and open the request form linked on the page.",
          <<~TEXT.chomp,
            Give the app's name, its Apple ID (#{app[:id]}), and who it is for:
            #{config.audience}.
          TEXT
          "Submit. Apple answers by email; the link to hand out then shows in App Store Connect.",
        ],
        ["Apple's unlisted distribution page", UNLISTED],
      )
    end

    def website_step(key, text, page)
      return if Array(settings[:done]).include?(key.to_s)

      step("On the website (once)")
      pause(text, page: page)
      save(done: Array(settings[:done]) | [key.to_s])
    end

    # Each refusal lists what is missing; fixed on the website, it is tried again.
    def submit(version, build)
      step("Submit")
      current = version.dig(:attributes, :releaseType) || "MANUAL"
      release = choose("Once Apple approves it", RELEASES, default: current)
      connect.update(:appStoreVersions, version[:id], { releaseType: release })
      label = "#{version_string(version)} (#{build.dig(:attributes, :version)})"
      raise Interrupt unless yes?("Submit #{label} for App Review?")

      begin
        send_for_review(version)
      rescue Connect::Refused => e
        warn("App Store Connect needs more before it takes the submission:")
        e.problems.each { |problem| say("  #{problem}") }
        say(CHINA_HINT) if e.problems.any? { |problem| problem.include?(COMPLIANCE_BLOCK) }
        pause("Fix each of those on the page, saving as you go.", page: version_page)
        retry
      end
      note_changes(:released_through)
      done("#{label} is waiting for review; most take a day or two, and Apple emails each step")
      say(version_page.last)
      say("Once it's approved, run this again to release it.") if release == "MANUAL"
    end

    def send_for_review(version)
      filters = {
        "filter[app]":      app[:id],
        "filter[platform]": :IOS,
        "filter[state]":    "READY_FOR_REVIEW,UNRESOLVED_ISSUES",
      }
      submission = connect.list("/v1/reviewSubmissions", filters).first
      submission ||= connect.create(:reviewSubmissions, { platform: :IOS }, app: link(app))
      add_to_submission(submission, version)
      connect.update(:reviewSubmissions, submission[:id], { submitted: true })
    end

    # A refusal here is Apple's list of what the version still needs, so it goes to the person.
    def add_to_submission(submission, version)
      path = "/v1/reviewSubmissions/#{submission[:id]}/items"
      items = connect.list(path, { include: :appStoreVersion })
      added = items.any? { |item|
        item.dig(:relationships, :appStoreVersion, :data, :id) == version[:id]
      }
      return if added

      connect.create(
        :reviewSubmissionItems,
        {},
        reviewSubmission: link(submission),
        appStoreVersion:  link(version),
      )
    end
  end
end

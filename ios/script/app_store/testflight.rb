require "open3"
require "net/http"
require_relative "build"

module AppStore
  # bin/testflight: a build to the internal testers. Makes and uploads one
  # (or sends on the newest one already there), waits for Apple's processing,
  # notes what to test, hands it to the internal group and adds testers.
  class TestFlight < Flow
    # Internal testers have to be App Store Connect users with one of these roles.
    TESTER_ROLES = %w[ACCOUNT_HOLDER ADMIN APP_MANAGER DEVELOPER MARKETING].freeze
    # What someone invited only to test is made: Developer, seeing this app alone.
    INVITED_ROLE = "DEVELOPER".freeze
    TESTFLIGHT_APP = "https://apps.apple.com/app/testflight/id899247664".freeze
    # Where the site keeps each app's install link (the same key `bin/ios <app> needs` uses).
    INSTALL_LINK_URL = "https://ardesian.com/api/v1/app_installs/link".freeze
    # What Beta App Review asks for before a build reaches an external group.
    BETA_REVIEW_FIELDS = [
      [:contactFirstName, "Contact first name"],
      [:contactLastName, "Contact last name"],
      [:contactPhone, "Contact phone (+1 555 555 5555)"],
      [:contactEmail, "Contact email"],
      [:demoAccountName, "Demo account username"],
      [:demoAccountPassword, "Demo account password"],
    ].freeze
    # The most TestFlight takes for What to Test.
    NOTE_LIMIT = 4000
    # Past this the commits' changes go to Haiku as a list of files touched instead.
    DIFF_LIMIT = 300_000
    # How long Haiku gets to write the note before the commit list stands in for it.
    NOTE_TIMEOUT = 120
    # %s is what the app is (Config#note_subject).
    NOTE_PROMPT = <<~TEXT.tr("\n", " ").strip
      You write the What to Test note for a TestFlight build of %s. You get the commits since
      the last tested build, each with what it changed in the app's code. Write what a tester
      would notice, one short line per change, each starting with "• ", related commits folded
      into one line, the most noticeable first, ten lines at most. Plain words: no file, class
      or function names, no markdown, no heading, no intro or sign-off. Leave out what a tester
      can't see. Reply with the lines and nothing else.
    TEXT

    def run
      title("#{config.name} to TestFlight")
      builder = Build.new(self)
      build = waiting_build(builder)
      build ||= builder.find(builder.make, marketing_version)
      number = build&.dig(:attributes, :version) || settings[:last_build]
      version = build ? version_of(build) : marketing_version
      build = builder.processed(number, version)
      step("Build #{version} (#{number})")
      no_encryption(build)
      what_to_test(build)
      group = internal_group
      hand_over(build, group)
      testers(group)
      external(build)
      finish(version, number)
    end

    private

    def link(...) = Connect.link(...)

    # The newest build, sent on instead of making another when the person says so. Making a new
    # one is the suggestion whenever the app has changed since that one went up.
    def waiting_build(builder)
      newest = builder.recent.first
      return if newest.nil? || newest.dig(:attributes, :expired)

      attributes = newest[:attributes]
      state = attributes[:processingState].downcase.tr("_", " ")
      changed = changed_since?(Time.parse(attributes[:uploadedDate]))
      step("Newest build")
      uploaded = ago(attributes[:uploadedDate])
      say("#{version_of(newest)} (#{attributes[:version]}), uploaded #{uploaded}, #{state}")
      say(changed ? "The app has changed since." : "The app hasn't changed since.")
      return if yes?("Make a new build?", default: changed)

      newest
    end

    # Whether the app's folder has a commit newer than `time`, or changes not committed yet.
    # Its Markdown is only notes, and changes nothing in a build.
    def changed_since?(time)
      paths = ["--", ".", ":!*.md"]
      committed = git("log", "-1", "--format=%ct", *paths).to_i
      Time.at(committed) > time || !git("status", "--porcelain", *paths).empty?
    end

    def version_of(build)
      connect.record("/v1/builds/#{build[:id]}/preReleaseVersion")&.dig(:attributes, :version)
    end

    # Info.plist says so already; a build uploaded before it did still asks.
    def no_encryption(build)
      return unless build.dig(:attributes, :usesNonExemptEncryption).nil?

      connect.update(:builds, build[:id], { usesNonExemptEncryption: false })
      done("Export compliance: no encryption beyond Apple's own")
    end

    def what_to_test(build)
      notes = connect.list("/v1/builds/#{build[:id]}/betaBuildLocalizations")
      note = notes.find { |found| found.dig(:attributes, :locale) == "en-US" } || notes.first
      say("Testers see this note with the build in the TestFlight app, under What to Test.")
      suggested = note&.dig(:attributes, :whatsNew) || tester_note(:tested_through)
      suggested ||= config.first_note
      text = take_note(suggested)
      if note
        connect.update(:betaBuildLocalizations, note[:id], { whatsNew: text })
      else
        attributes = { locale: "en-US", whatsNew: text }
        connect.create(:betaBuildLocalizations, attributes, build: link(build))
      end
      note_changes(:tested_through)
      done("What to test noted")
    end

    # A note of several lines is shown whole, then kept with Enter or replaced by typing one.
    def take_note(suggested)
      return ask("What to test", default: suggested) unless suggested.include?("\n")

      suggested.each_line { |line| say("  #{line.chomp}") }
      return suggested if yes?("Use this note?")

      ask("What to test")
    end

    # What changed in the app since the commit noted under key, written up for testers by
    # Claude Haiku. The commit subjects joined stand in when it can't be asked or doesn't answer.
    def tester_note(key)
      subjects = changes_since(key)
      return unless subjects

      range = "#{settings[key]}..HEAD"
      changes = git("log", "-p", "--format=%n== %s", range, "--", ".")
      if changes.length > DIFF_LIMIT
        changes = git("log", "--stat", "--format=%n== %s", range, "--", ".")
      end
      count = git("rev-list", "--count", range, "--", ".")
      say("Asking Claude Haiku to write the note from #{count} commits…")
      note = haiku(format(NOTE_PROMPT, config.note_subject), changes)
      return note if note && note.length <= NOTE_LIMIT

      warn("Haiku didn't write one; the commit subjects stand in")
      subjects
    end

    # Through the login shell, whose `claude` picks the signed-in account for this folder. Nil on
    # any failure or after NOTE_TIMEOUT.
    def haiku(prompt, input)
      command = 'claude -p --model haiku --tools "" --no-session-persistence --system-prompt "$1"'
      arguments = ["zsh", "-ic", command, "zsh", prompt]
      Open3.popen2(*arguments, chdir: config.dir) { |stdin, stdout, waiter|
        stdin.write(input)
        stdin.close
        reader = Thread.new { stdout.read }
        unless waiter.join(NOTE_TIMEOUT)
          Process.kill(:TERM, waiter.pid)
          return
        end
        output = reader.value.to_s.strip
        output if waiter.value.success? && !output.empty?
      }
    rescue SystemCallError, IOError
      nil
    end

    def internal_group
      loop do
        groups = connect.list("/v1/apps/#{app[:id]}/betaGroups")
        found = groups.find { |group| group.dig(:attributes, :isInternalGroup) }
        return found if found

        begin
          return create_group
        rescue Connect::Refused => e
          warn("Apple wouldn't make the tester group from here: #{e.problems.first}")
          pause(
            [
              "In the left column, click the + beside Internal Testing.",
              "Name it #{config.group}, tick Enable automatic distribution, and click Create.",
            ],
            page: website("TestFlight", "testflight/ios"),
          )
        end
      end
    end

    def create_group
      attributes = { name: config.group, isInternalGroup: true, hasAccessToAllBuilds: true }
      created = connect.create(:betaGroups, attributes, app: link(app))
      done("Internal group #{config.group} made; every new build reaches it")
      created
    end

    def hand_over(build, group)
      name = group.dig(:attributes, :name)
      return done("#{name} gets every build") if group.dig(:attributes, :hasAccessToAllBuilds)

      connect.post("/v1/betaGroups/#{group[:id]}/relationships/builds", [link(build)])
      done("Given to #{name}")
    end

    # Someone invited from here sees only this app, so once they accept they're added without a
    # question. The rest of the team is asked about once, and a no is kept in left_out.
    def testers(group)
      step("Testers")
      testing = connect.list("/v1/betaGroups/#{group[:id]}/betaTesters")
      testing.each { |tester| done(person(tester[:attributes])) }
      emails = testing.map { |tester| tester.dig(:attributes, :email).to_s.downcase }
      left_out = Array(settings[:left_out])
      users = connect.list("/v1/users").select { |user|
        Array(user.dig(:attributes, :roles)).intersect?(TESTER_ROLES) &&
          !emails.include?(username(user))
      }
      users.each do |user|
        attributes = user[:attributes]
        unless attributes[:allAppsVisible]
          add_tester(group, attributes) if sees_app?(user)
          next
        end
        next if left_out.include?(username(user))

        question = "#{person(attributes)} is on your team but not testing. Add them?"
        next add_tester(group, attributes) if yes?(question, default: false)

        left_out |= [username(user)]
        save(left_out: left_out)
      end
      connect.list("/v1/userInvitations").each do |invited|
        warn("#{person(invited[:attributes])} hasn't accepted yet; run this again after they do")
      end
      invite_more
    end

    def username(user) = user.dig(:attributes, :username).to_s.downcase

    # Someone who sees only some apps was invited for those, and Apple won't put them in the
    # group of an app they can't see.
    def sees_app?(user)
      connect.list("/v1/users/#{user[:id]}/visibleApps").any? { |visible| visible[:id] == app[:id] }
    end

    # One person Apple won't take leaves the rest of the run going.
    def add_tester(group, user)
      attributes = {
        email:     user[:username],
        firstName: user[:firstName],
        lastName:  user[:lastName],
      }
      connect.create(:betaTesters, attributes, betaGroups: [link(group)])
      done("Added #{person(user)}")
    rescue Connect::Refused => e
      raise unless e.status == 409

      warn("Apple wouldn't add #{person(user)}: #{e.problems.first}")
    end

    # Testers have to be on the team first: invited, then added once they accept.
    def invite_more
      loop do
        email = ask("Invite someone new to test (email, Enter to skip)", required: false)
        break if email.empty?

        attributes = {
          email:          email,
          firstName:      ask("First name"),
          lastName:       ask("Last name"),
          roles:          [INVITED_ROLE],
          allAppsVisible: false,
        }
        connect.create(:userInvitations, attributes, visibleApps: [link(app)])
        done("Invited #{email}. Once they accept Apple's email, the next run adds them as a tester.")
      end
    end

    # The external group: anyone with its public link, which the site sends to people it adds
    # to a calendar. Apple opens a build to them only once Beta App Review has passed it, so each
    # build goes there.
    def external(build)
      return unless config.external_group

      step(config.external_group)
      group = external_group
      begin
        connect.post("/v1/betaGroups/#{group[:id]}/relationships/builds", [link(build)])
      rescue Connect::Refused => e
        raise unless e.status == 409
      end
      done("Given to #{config.external_group}")
      public_link(group)
      beta_review(build)
    end

    # Turned on once, and handed to the site each time, so its invites always carry it.
    def public_link(group)
      url = group.dig(:attributes, :publicLink)
      unless group.dig(:attributes, :publicLinkEnabled) && url
        changes = { publicLinkEnabled: true, publicLinkLimitEnabled: false }
        url = connect.update(:betaGroups, group[:id], changes).dig(:attributes, :publicLink)
      end
      return say("Apple gave no public link for #{config.external_group}.") if url.nil?

      done("Public link #{url}")
      give_site_link(url)
    end

    def give_site_link(url)
      key = ENV.fetch("ARCANA_API_KEY", nil)
      return say("ARCANA_API_KEY isn't set, so the site doesn't have this link yet.") if key.nil?

      uri = URI(INSTALL_LINK_URL)
      headers = { "Authorization" => "Bearer #{key}", "Accept" => "application/json" }
      request = Net::HTTP::Patch.new(uri, headers)
      request.set_form_data(app: config.site_app, url: url)
      timeouts = { use_ssl: true, open_timeout: 10, read_timeout: 15 }
      reply = Net::HTTP.start(uri.host, uri.port, **timeouts) { |http| http.request(request) }
      return done("The site's invites carry it") if reply.is_a?(Net::HTTPSuccess)

      say("The site didn't take the link (#{reply.code}).")
    rescue StandardError => e
      say("Couldn't reach the site to give it the link: #{e.message}")
    end

    def external_group
      groups = connect.list("/v1/apps/#{app[:id]}/betaGroups")
      found = groups.find { |group|
        attributes = group[:attributes]
        !attributes[:isInternalGroup] && attributes[:name] == config.external_group
      }
      return found if found

      created = connect.create(:betaGroups, { name: config.external_group }, app: link(app))
      done("Made the group #{config.external_group}")
      created
    end

    def beta_review(build)
      submitted = connect.record("/v1/builds/#{build[:id]}/betaAppReviewSubmission")
      state = submitted&.dig(:attributes, :betaReviewState)
      return done("Beta App Review: #{state.downcase.tr("_", " ")}") if state

      beta_test_information
      beta_review_details
      connect.create(:betaAppReviewSubmissions, {}, build: link(build))
      done("Sent to Beta App Review")
      say("#{config.external_group} gets it once Apple passes it, usually within a day.")
    end

    # What testers outside the team read, and where their feedback goes.
    def beta_test_information
      found = connect.list("/v1/apps/#{app[:id]}/betaAppLocalizations")
      local = found.find { |one| one.dig(:attributes, :locale) == "en-US" } || found.first
      attributes = local&.dig(:attributes) || {}
      return if attributes[:feedbackEmail] && attributes[:description]

      changes = {
        description:   attributes[:description] || config.beta_description,
        feedbackEmail: attributes[:feedbackEmail] || ask("Email for testers' feedback"),
      }
      if local
        connect.update(:betaAppLocalizations, local[:id], changes)
      else
        connect.create(:betaAppLocalizations, changes.merge(locale: "en-US"), app: link(app))
      end
      done("Test information saved")
    end

    # Who Apple calls about a build, and the account its reviewer signs in with.
    def beta_review_details
      detail = connect.record("/v1/apps/#{app[:id]}/betaAppReviewDetail")
      attributes = detail&.dig(:attributes) || {}
      missing = BETA_REVIEW_FIELDS.reject { |field, _| attributes[field] }
      return if missing.empty?

      say("Beta App Review needs a contact and a demo account to sign in with.")
      changes = missing.to_h { |field, question|
        [field, ask(question, secret: field == :demoAccountPassword)]
      }
      changes[:demoAccountRequired] = true
      changes[:notes] = attributes[:notes] || config.review_notes
      connect.update(:betaAppReviewDetails, detail[:id], changes)
      done("Beta review details saved")
    end

    def person(attributes)
      name = [attributes[:firstName], attributes[:lastName]].compact.join(" ")
      "#{name} (#{attributes[:email] || attributes[:username]})"
    end

    def finish(version, number)
      step("Done")
      done("#{version} (#{number}) is on TestFlight")
      say("Testers install TestFlight, then open Apple's email or find #{config.name} in it:")
      say(TESTFLIGHT_APP)
      say("The build: #{app_link("testflight/ios")}")
    end
  end
end

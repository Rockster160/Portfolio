require "json"
require_relative "testflight"

module AppStore
  # What a calendar's People page asks of TestFlight, run with nobody at the keyboard: the
  # laptop's Byte server runs ios/<app>/bin/testers, since the API key lives only on this Mac.
  # It never asks or pauses, and its last line is one line of JSON for the server to read.
  #
  #   invite EMAIL FIRST LAST  someone added to a calendar
  #   sync                     adds whoever has accepted their team invite since
  #
  # Two ways in. Once Beta App Review has passed a build in the outside group, the public link
  # in their welcome email is all they need. Until then they're invited to the team, seeing this
  # app alone, and become internal testers once they accept, with no review at all.
  class Testers < Flow
    # A build in one of these is open to the outside group's public link.
    OPEN_STATES = %w[READY_FOR_BETA_TESTING IN_BETA_TESTING].freeze

    def self.main(config, arguments)
      action, *rest = arguments
      reply = new(config).public_send(:"#{action}!", *rest) if %w[invite sync].include?(action)
      reply ||= { ok: false, error: "usage: testers invite EMAIL FIRST LAST | testers sync" }
      puts(JSON.generate(reply))
      exit(reply[:ok] ? 0 : 1)
    rescue Error, Connect::Refused, ArgumentError => e
      puts(JSON.generate({ ok: false, error: e.message.lines.first.to_s.strip }))
      exit(1)
    end

    # testing: they can install it now. external: the public link in their email does it.
    # team_invited: Apple has emailed them an invitation to the team, to accept first.
    def invite!(email, first_name, last_name)
      email = email.to_s.strip.downcase
      @testing = sync![:testing]
      return reply(:testing, email) if @testing.include?(email)
      return reply(:external, email) if outside_open?

      member = team_member(email)
      if member
        # A role TestFlight can't take, such as Sales, is the TestFlight script's to change.
        return reply(:team_invited, email) unless tester_role?(member)

        add_member(member)
        @testing << email
        return reply(:testing, email)
      end
      return reply(:team_invited, email) if invited?(email)

      attributes = {
        email:          email,
        firstName:      first_name,
        lastName:       last_name,
        roles:          [TestFlight::INVITED_ROLE],
        allAppsVisible: false,
      }
      connect.create(:userInvitations, attributes, visibleApps: [link(app)])
      reply(:team_invited, email)
    end

    # Adds every team member who sees this app alone and isn't testing yet: the people invited
    # from here, once they've accepted. Someone who sees every app is the TestFlight script's to
    # ask about, never added from here.
    def sync!
      group = internal_group
      testing = emails(connect.list("/v1/betaGroups/#{group[:id]}/betaTesters"))
      connect.list("/v1/users").each do |user|
        email = username(user)
        next if testing.include?(email) || !tester_role?(user)
        next if user.dig(:attributes, :allAppsVisible) || !sees_app?(user)

        add_tester(group, user)
        testing << email
      end
      { ok: true, testing: testing }
    end

    private

    def reply(state, email) = { ok: true, state: state, email: email, testing: @testing || [] }

    def link(...) = Connect.link(...)

    # Never the TestFlight script's prompts: no key or no app record is a plain failure here.
    def connect
      raise Error, "No App Store Connect key on this Mac: run bin/testflight once" unless key_ready?

      super
    end

    def app
      @app ||= find_app || raise(Error, "App Store Connect has no app for #{config.bundle_id}")
    end

    def internal_group
      groups = connect.list("/v1/apps/#{app[:id]}/betaGroups")
      found = groups.find { |group| group.dig(:attributes, :isInternalGroup) }
      found || raise(Error, "#{config.name} has no internal tester group: run bin/testflight once")
    end

    # Whether the newest build in the outside group has passed Beta App Review.
    def outside_open?
      return false unless config.external_group

      group = connect.list("/v1/apps/#{app[:id]}/betaGroups").find { |found|
        attributes = found[:attributes]
        !attributes[:isInternalGroup] && attributes[:name] == config.external_group
      }
      return false unless group&.dig(:attributes, :publicLinkEnabled)

      newest = connect.list("/v1/betaGroups/#{group[:id]}/builds").max_by { |build|
        build.dig(:attributes, :uploadedDate).to_s
      }
      return false if newest.nil?

      detail = connect.record("/v1/builds/#{newest[:id]}/buildBetaDetail")
      OPEN_STATES.include?(detail&.dig(:attributes, :externalBuildState))
    end

    def team_member(email)
      connect.list("/v1/users").find { |user| username(user) == email }
    end

    # Someone already on the team: shown this app if they couldn't see it, then added.
    def add_member(user)
      unless user.dig(:attributes, :allAppsVisible) || sees_app?(user)
        connect.post("/v1/users/#{user[:id]}/relationships/visibleApps", [link(app)])
      end
      add_tester(internal_group, user)
    end

    def invited?(email)
      connect.list("/v1/userInvitations").any? { |invite|
        invite.dig(:attributes, :email).to_s.downcase == email
      }
    end

    def add_tester(group, user)
      attributes = user[:attributes]
      tester = {
        email:     attributes[:username],
        firstName: attributes[:firstName],
        lastName:  attributes[:lastName],
      }
      connect.create(:betaTesters, tester, betaGroups: [link(group)])
    rescue Connect::Refused => e
      raise unless e.status == 409
    end

    def tester_role?(user)
      Array(user.dig(:attributes, :roles)).intersect?(TestFlight::TESTER_ROLES)
    end

    def sees_app?(user)
      connect.list("/v1/users/#{user[:id]}/visibleApps").any? { |visible| visible[:id] == app[:id] }
    end

    def username(user) = user.dig(:attributes, :username).to_s.downcase

    def emails(testers) = testers.map { |tester| tester.dig(:attributes, :email).to_s.downcase }
  end
end

# The GitHub repos a build can be for. ByteSlime has to be a collaborator on
# each, and each needs the same webhook as Portfolio (FeatureBuilder.github!)
# for its PR's review and merge to reach the build.
#
# A repo that LANDS has its approved PRs merged by the build's own session, in
# the merge queue, and put live by its deploy: Portfolio's ships from the push,
# and each one in DEPLOYS runs from the merge (FeatureBuildDeployWorker). A PR
# anywhere else is merged by its owner, and its build is then left to pull on
# the laptop until the laptop's checkout has it (FeatureBuild.to_pull).
#
# A model reads the request and picks one. Anything it says that isn't one of
# these is Portfolio.
module FeatureBuilder
  module Repos
    module_function

    PORTFOLIO = "Rockster160/Portfolio".freeze

    # What each one is, as the model is told it.
    LIST = {
      PORTFOLIO                 => "Portfolio, the Rails app at ardesian.com: Incantation, Arcana, " \
                                   "Familiar and its companions, lists, chores, the dashboard, and the " \
                                   "Feature Builder itself. Every automation they describe " \
                                   "is a spell here, including ones that drive Home " \
                                   "Assistant devices, and so is anything about leaving or " \
                                   "arriving home, who is home or awake, the car, or the familiar " \
                                   "asking them something. The default.",
      "Rockster160/hass-config" => "The Home Assistant install itself on the Raspberry Pi: its " \
                                   "YAML, Zigbee pairing, cameras and HA dashboards. Only for a " \
                                   "change to HA's own config.",
      "Rockster160/ParkourUtah" => "The Parkour Utah gym's website (PKUT), a separate Rails app.",
      "Rockster160/slime-civ"   => "Slime Civ, a colony sim game in one HTML file of plain JavaScript.",
    }.freeze

    # What puts a merge live, for each repo that lands besides Portfolio. Each
    # takes `call(user, restart:)` and raises its own Failed with a reason.
    DEPLOYS = {
      "Rockster160/hass-config" => :HassDeploy,
    }.freeze

    MODEL = BranchName::MODEL
    MAX_CHARS = 2_000

    # The repo `request` is for, as owner/name.
    def for(request, user:)
      return PORTFOLIO if LIST.one?

      result = ::Familiar::Oracle::Client.new(model: MODEL).stream(
        instructions: prompt,
        input:        [{ role: :user, content: [{ type: :input_text, text: request.to_s[0, MAX_CHARS] }] }],
      )
      record_usage(result, user)
      result[:ok] ? match(result[:text]) : PORTFOLIO
    rescue StandardError => e
      Rails.logger.warn("[FeatureBuilder::Repos] #{e.class}: #{e.message}")
      PORTFOLIO
    end

    def prompt
      repos = LIST.map { |repo, about| "- #{short_name(repo)}: #{about}" }
      <<~PROMPT
        You pick which repo a feature request is for. The repos:

        #{repos.join("\n")}

        Reply with the repo's name only. When the request doesn't clearly name
        another one, or could be any of them, reply "#{short_name(PORTFOLIO)}".
      PROMPT
    end

    # The listed repo an answer names, by its name or owner/name.
    def match(text)
      said = text.to_s.lines.first.to_s.strip.delete("`\"'*.").downcase
      LIST.keys.find { |repo| [repo.downcase, short_name(repo).downcase].include?(said) } || PORTFOLIO
    end

    def short_name(repo)
      repo.to_s.split("/").last
    end

    def portfolio?(repo)
      repo.to_s.casecmp?(PORTFOLIO)
    end

    def landed
      [PORTFOLIO, *DEPLOYS.keys]
    end

    def lands?(repo)
      landed.include?(repo.to_s)
    end

    # The deploy a merge in `repo` runs, or nil for one with none of its own.
    def deploy_for(repo)
      DEPLOYS[repo.to_s]&.then { |name| Object.const_get(name) }
    end

    def record_usage(result, user)
      ::FamiliarUsage.record!(result, user: user, kind: :build_repo)
    rescue StandardError => e
      Rails.logger.warn("[FeatureBuilder::Repos] usage record failed: #{e.class}: #{e.message}")
    end
  end
end

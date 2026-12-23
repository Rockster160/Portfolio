module AppStore
  # Everything the scripts say or do that belongs to one app: its identity, where
  # its project lives, and the words its store listing and App Review start from.
  # Each app under ios/ has one (ios/<app>/app_store.rb), and its bin/ scripts
  # hand it to the flows.
  class Config
    attr_reader(
      :name,
      :bundle_id,
      :sku,
      :dir,
      :project,
      :scheme,
      :xcconfigs,
      :settings_name,
      :new_app_name,
      :group,
      :first_note,
      :note_subject,
      :site,
      :description,
      :keywords,
      :support_url,
      :privacy_url,
      :update_note,
      :categories,
      :review_notes,
      :third_party_hint,
      :age_rating_steps,
      :app_privacy_steps,
      :audience,
      :unlisted,
      :external_group,
      :site_app,
      :beta_description,
      :ipad,
    )

    # dir: the app's folder under ios/. xcconfigs: files that may set
    # DEVELOPMENT_TEAM, relative to dir, read in order with the last one winning.
    def initialize(name:, bundle_id:, dir:, **options)
      @name = name
      @bundle_id = bundle_id
      @dir = dir
      @sku = options.fetch(:sku, "#{name.downcase}-ios")
      @project = options.fetch(:project, "#{name}.xcodeproj")
      @scheme = options.fetch(:scheme, name)
      @xcconfigs = options.fetch(:xcconfigs, [])
      @settings_name = options.fetch(:settings_name, name.downcase)
      @new_app_name = options.fetch(:new_app_name, name)
      @group = options.fetch(:group, "#{name} team")
      @first_note = options.fetch(:first_note)
      # What the app is, as the What to Test note's writer is told.
      @note_subject = options.fetch(:note_subject, "#{name}, an iPhone app")
      @site = options.fetch(:site)
      @description = options.fetch(:description)
      @keywords = options.fetch(:keywords)
      @support_url = options.fetch(:support_url, @site)
      @privacy_url = options.fetch(:privacy_url, "#{@site}/privacy-policy")
      @update_note = options.fetch(:update_note, "Improvements and fixes.")
      @categories = options.fetch(:categories)
      @review_notes = options.fetch(:review_notes)
      @third_party_hint = options.fetch(:third_party_hint, nil)
      @age_rating_steps = options.fetch(:age_rating_steps)
      @app_privacy_steps = options.fetch(:app_privacy_steps)
      # Unlisted: kept out of search, reached only by its link, which Apple has to agree to.
      # An app that isn't has no audience to describe to Apple.
      @unlisted = options.fetch(:unlisted, true)
      @audience = @unlisted ? options.fetch(:audience) : options.fetch(:audience, nil)
      # A TestFlight group for people outside the team, who join by its public
      # link. Each build is sent to Beta App Review for it.
      @external_group = options.fetch(:external_group, nil)
      # The app's name on the site (AppDevice::APPS), which keeps its link and build's end date.
      @site_app = options.fetch(:site_app, File.basename(dir).to_sym)
      # What testers outside the team read about the app in TestFlight.
      @beta_description = options.fetch(:beta_description, @description)
      # Whether the app runs on iPad too, which has the store ask for iPad screenshots.
      @ipad = options.fetch(:ipad, false)
    end

    def project_yml = File.join(dir, "project.yml")
  end
end

module ListsHelper
  # Raise when a change to the lists pages' markup has to reach phones that
  # already hold a copy. A change to the JS or CSS moves the version by itself;
  # an ERB-only change moves no asset digest, so without this the offline
  # worker would keep serving the old page.
  LISTS_SHELL_EPOCH = 1
  # Views that set their own behavior through the query (a kiosk, a list that
  # clears itself, spell buttons) are pages of their own, never switched in
  # place or kept offline.
  LISTS_SHELL_EXCLUDED_PARAMS = [:mode, :reset, :t, :clear].freeze

  def lists_shell?
    controller_name == "lists" &&
      action_name.in?(["index", "show"]) &&
      LISTS_SHELL_EXCLUDED_PARAMS.none? { |key| params[key].present? }
  end

  def lists_shell_version
    parts = [
      LISTS_SHELL_EPOCH.to_s,
      Rails.application.config.assets.version.to_s,
      lists_asset_digest("application.js"),
      lists_asset_digest("application.css"),
    ]
    digest = Digest::SHA1.hexdigest(parts.compact.join("|"))[0, 12]
    Rails.env.development? ? "dev-#{Time.current.to_i}" : digest
  end

  def lists_worker_path
    "/lists_worker.js?v=#{lists_shell_version}"
  end

  private

  def lists_asset_digest(path)
    asset_path(path)
  rescue StandardError
    nil
  end
end

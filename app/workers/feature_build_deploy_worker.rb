# Puts a merged build live in a repo with a deploy of its own
# (FeatureBuilder::Repos::DEPLOYS). Its card says when it's live, and a deploy
# that fails says why in its thread.
class FeatureBuildDeployWorker
  include Sidekiq::Worker

  sidekiq_options queue: :default, retry: false

  def perform(build_id, restart=false)
    build = FeatureBuild.find_by(id: build_id)
    deploy = build && FeatureBuilder::Repos.deploy_for(build.repo)
    return if deploy.nil?

    deploy.call(build.user, restart: restart)
    build.update!(deployed_at: Time.current, error: nil)
  rescue StandardError => e
    raise if build.nil?

    FeatureBuilder.deploy_failed!(build, e.is_a?(deploy::Failed) ? e.message : e.class.name)
  end
end

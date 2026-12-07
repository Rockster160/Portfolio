# The databases a checkout runs against, named after its directory: Portfolio--rn-feature-x
# gets Portfolio_development_rn_feature_x and Portfolio_test_rn_feature_x, so a migration or a
# suite in one worktree never touches another's, or the main checkout's. The main checkout, and
# any folder not named that way (the Mini's builder worktrees), keeps the plain names.
# Plain Ruby: bin/checkout-databases and wt need the names before the app can boot.
module CheckoutDatabase
  TEST = "Portfolio_test".freeze
  DEVELOPMENT = "Portfolio_development".freeze
  ROOT = File.expand_path("..", __dir__)

  def self.test(root=ROOT) = named(TEST, root)

  def self.development(root=ROOT) = named(DEVELOPMENT, root)

  # Postgres cuts names at 63 bytes.
  def self.named(base, root)
    worktree = File.basename(root)[/\APortfolio--(.+)\z/, 1]
    worktree ? "#{base}_#{worktree.gsub(/\W/, "_")}"[0, 63] : base
  end
end

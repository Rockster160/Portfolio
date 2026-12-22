# The databases a checkout runs against, named after its directory: Portfolio--rn-feature-x
# gets Portfolio_development_rn_feature_x and Portfolio_test_rn_feature_x, so a migration or a
# suite in one worktree never touches another's, or the main checkout's. The main checkout, and
# any folder not named either way, keeps the plain names.
#
# A Mini builder's worktree (.claude/worktrees/fb-128) gets its own test database and shares
# development. Builds run side by side, and in one test database each build's migrations reach
# the others' schema dumps, and each suite's schema reload drops the tables another suite is
# using. Builds never migrate or read development, so sharing it costs nothing.
# Plain Ruby: bin/checkout-databases and wt need the names before the app can boot.
module CheckoutDatabase
  TEST = "Portfolio_test".freeze
  DEVELOPMENT = "Portfolio_development".freeze
  ROOT = File.expand_path("..", __dir__)
  BUILD_RX = %r{/\.claude/worktrees/(fb-\d+)\z}

  def self.test(root=ROOT) = named(TEST, root, build: true)

  def self.development(root=ROOT) = named(DEVELOPMENT, root)

  # Postgres cuts names at 63 bytes.
  def self.named(base, root, build: false)
    worktree = File.basename(root)[/\APortfolio--(.+)\z/, 1]
    worktree ||= File.expand_path(root)[BUILD_RX, 1] if build
    worktree ? "#{base}_#{worktree.gsub(/\W/, "_")}"[0, 63] : base
  end
end

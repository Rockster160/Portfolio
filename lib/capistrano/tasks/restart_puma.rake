namespace :deploy do
  # `portfolio-puma` (config/server) starts the new release beside the running one and switches
  # nginx once it answers. A server without it gets the plain restart.
  desc "Bring the new release up in Puma"
  task :restart_puma do
    on roles(:app) do
      if test("[ -x /usr/local/sbin/portfolio-puma ]")
        execute :sudo, "/usr/local/sbin/portfolio-puma deploy"
      else
        execute :sudo, "/bin/systemctl restart puma_portfolio_production"
      end
    end
  end
end

after "deploy:published", "deploy:restart_puma"

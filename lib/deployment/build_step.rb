module Deployment
  # The image build's asset step (Dockerfile: `SECRET_KEY_BASE_DUMMY=1 ./bin/rails
  # assets:precompile`). It boots the application without the runtime secrets
  # (the server's .env is not available while the image is built), so the
  # runtime readiness guards (EmailReadinessGuard, EncryptionReadinessGuard)
  # would refuse it although it never serves a request or sends anything.
  #
  # Narrow on purpose: both signals together, never one alone —
  #   * SECRET_KEY_BASE_DUMMY, Rails' own marker for "booted only to build"
  #     (it replaces secret_key_base with a throwaway value, so such a process
  #     can never be a working server); and
  #   * the process is the Rake command whose every top-level task is an asset
  #     task (assets:precompile, assets:clean, assets:clobber).
  # A server, console, runner, job worker or any other task keeps every guard.
  module BuildStep
    ASSET_TASKS = %w[assets:precompile assets:clean assets:clobber].freeze

    module_function

    def asset_precompile?(env: ENV, tasks: top_level_tasks)
      env["SECRET_KEY_BASE_DUMMY"].present? && tasks.any? && tasks.all? { |task| ASSET_TASKS.include?(task) }
    end

    def top_level_tasks
      defined?(Rake.application) ? Array(Rake.application.top_level_tasks).map(&:to_s) : []
    end
  end
end

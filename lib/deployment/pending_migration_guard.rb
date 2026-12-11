module Deployment
  # Refuses to start a production web server against a database with pending
  # migrations (owner decision M4, 2026-12-11): migrations run only through the
  # explicit `bin/migrate` step, so new code never boots on an old schema.
  module PendingMigrationGuard
    class PendingMigrations < StandardError; end

    module_function

    def check!(migration_context = ActiveRecord::Base.connection_pool.migration_context)
      pending = migration_context.migrations.map(&:version) - migration_context.get_all_versions
      return if pending.empty?

      raise PendingMigrations,
            "Refusing to start: #{pending.size} pending database migration(s) (#{pending.sort.first(5).join(', ')}" \
            "#{'…' if pending.size > 5}). Run the explicit step `bin/migrate` (DEPLOY.md) after approval."
    end

    def applies?(env: Rails.env, server: defined?(Rails::Server))
      env.production? && server.present?
    end
  end
end

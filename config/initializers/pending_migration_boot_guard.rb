# Production web servers never boot against pending migrations, and never run
# them (owner decision M4). See lib/deployment/pending_migration_guard.rb.
Rails.application.config.after_initialize do
  Deployment::PendingMigrationGuard.check! if Deployment::PendingMigrationGuard.applies?
end

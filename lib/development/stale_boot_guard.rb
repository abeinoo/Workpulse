require "fileutils"
require "active_support/actionable_error"

module Development
  # Development only (config/environments/development.rb).
  #
  # Boot code runs once, when the server process starts: config/application.rb,
  # config/environments/*.rb and every config/initializers/*.rb. A code reload
  # re-loads app/ and re-runs the to_prepare callbacks that boot REGISTERED, but
  # it never runs an initializer that was added or changed after boot.
  #
  # The cross-domain contracts are wired that way (one initializer per contract,
  # e.g. config/initializers/organization_access_location_warehouse.rb). A server
  # started before such an initializer existed reloads the new contract module
  # yet never registers its handler, so the first call raises the contract's
  # NotRegistered: the Location edit page after PR #180, Dec 2026.
  #
  # This middleware stops every request once boot code has changed since this
  # process started, naming the files and the one remedy (restart), with a
  # "Restart the server" button (Puma's tmp_restart plugin, config/puma.rb).
  class StaleBootGuard
    WATCHED_GLOBS = %w[config/application.rb config/environments/*.rb config/initializers/**/*.rb].freeze

    class RestartRequired < StandardError
      include ActiveSupport::ActionableError

      action "Restart the server" do
        FileUtils.touch(Rails.root.join("tmp/restart.txt"))
      end
    end

    def initialize(app, root: Rails.root)
      @app       = app
      @root      = Pathname(root)
      @booted_at = Time.current
      @at_boot   = snapshot
    end

    def call(env)
      changed = changed_since_boot
      raise RestartRequired, message(changed) if changed.any?

      @app.call(env)
    end

    def changed_since_boot
      now = snapshot
      (now.keys | @at_boot.keys).reject { |path| now[path] == @at_boot[path] }.sort
    end

    private

    # relative path => mtime (nil once deleted).
    def snapshot
      WATCHED_GLOBS.flat_map { |glob| Dir.glob(glob, base: @root.to_s) }
                   .to_h { |path| [ path, File.mtime(@root.join(path)) ] }
    rescue Errno::ENOENT
      retry
    end

    def message(changed)
      <<~MSG.squish
        Boot code changed after this server started (#{@booted_at.strftime('%Y-%m-%d %H:%M:%S')}):
        #{changed.join(', ')}. Initializers and environment files run only at boot; a code reload never re-runs
        them, so contract handlers they register would be missing (…::NotRegistered). Restart the server
        (bin/rails restart, or the button below).
      MSG
    end
  end
end

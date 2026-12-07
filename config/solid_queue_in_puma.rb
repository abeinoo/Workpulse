# Whether Puma runs the Solid Queue supervisor in-process (config/puma.rb).
#
# Only the explicit value "true" enables it — case-insensitive, surrounding
# whitespace ignored. A missing, empty, "false", "0", "1", "yes" or any other
# value leaves it OFF, so a stray or empty variable (e.g. a copied .env) can
# never start a job worker that writes to the database. Production sets it to
# "true" explicitly (docker-compose.yml, config/deploy.yml).
#
# Plain Ruby with no dependencies: config/puma.rb loads it before Rails boots.
module SolidQueueInPuma
  def self.enabled?(env = ENV)
    env["SOLID_QUEUE_IN_PUMA"].to_s.strip.casecmp?("true")
  end
end

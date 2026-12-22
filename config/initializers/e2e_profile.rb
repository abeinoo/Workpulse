# Test-only end-to-end profile; see lib/deployment/e2e_profile.rb. The outbox
# starts empty at every boot, so no code outlives the run that created it.
Rails.application.config.after_initialize do
  if Deployment::E2eProfile.active?
    Deployment::E2eProfile.check!
    Deployment::E2eOutbox.reset!
    Messaging::Adapters::Fake.observer = lambda do |sent|
      Deployment::E2eOutbox.append(channel: sent.channel, destination: sent.destination, code: sent.variables[:code])
    end
  end
end

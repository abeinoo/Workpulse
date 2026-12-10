# Messaging's Fake adapter keeps a process-local inbox; start every example empty.
RSpec.configure do |config|
  config.before do
    Messaging::Adapters::Fake.clear! if defined?(Messaging::Adapters::Fake)
  end
end

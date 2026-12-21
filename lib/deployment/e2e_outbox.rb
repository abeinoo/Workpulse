module Deployment
  # The one approved exception to "a plaintext code is never persisted" (D5,
  # Q6): under the end-to-end test profile, each code the Fake adapter accepts
  # is appended to a private file under tmp/, for the browser test that types it.
  #
  # Test environment only, checked here as well; the path is fixed; the file is
  # readable by its owner only, and writing is refused if that changed. Nothing
  # serves, logs or prints it.
  module E2eOutbox
    class Unsafe < StandardError; end

    MODE = 0o600

    module_function

    def path = Rails.root.join("tmp/e2e/otp-outbox.jsonl")

    def append(channel:, destination:, code:)
      return unless Rails.env.test? && E2eProfile.active? && code.present?

      line = JSON.generate({ at: Time.current.iso8601(3), channel: channel.to_s, destination: destination, code: code.to_s })
      open_private(File::APPEND) do |file|
        file.flock(File::LOCK_EX)
        file.write("#{line}\n")
      end
    end

    def reset!
      return unless Rails.env.test?

      FileUtils.mkdir_p(path.dirname)
      open_private(File::TRUNC) { nil }
    end

    # NOFOLLOW: a planted link never redirects the codes elsewhere.
    def open_private(flag)
      File.open(path, File::WRONLY | File::CREAT | File::NOFOLLOW | flag, MODE) do |file|
        raise Unsafe, "the outbox is readable by others" unless (file.stat.mode & 0o777) == MODE

        yield file
      end
    end
    private_class_method :open_private
  end
end

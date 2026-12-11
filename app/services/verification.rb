# One-time-code verification (Infrastructure; OTP P2,
# docs/architecture/otp_verification_architecture.md §4.1, §7, §12).
#
# Proves possession of a phone number or email address for a purpose. It never
# decides account status, membership or permissions — callers (Organization &
# Access) do, and canonicalize destinations before calling.
#
# Security properties:
#   * no plaintext code is persisted, enqueued, logged or returned — the
#     delivery job generates it, stores only an HMAC and hands it to Messaging;
#   * codes are bound to the challenge and its purpose (HMAC input) and compared
#     in constant time;
#   * attempts are counted under a row lock across resends; a resend or channel
#     switch invalidates the previous code at once (D8);
#   * a verified proof is consumed once, inside the caller's transaction;
#   * decoys behave exactly like real challenges for visible limits but are
#     never delivered and never verify, so callers can answer unknown
#     identifiers identically.
module Verification
  CHANNEL_KINDS = { "sms" => :phone, "whatsapp" => :phone, "email" => :email }.freeze

  Result = Struct.new(:ok, :record, :error, :retry_after, keyword_init: true) do
    def ok? = ok
  end

  Handle = Data.define(:public_id, :purpose, :channel, :destination_hint, :expires_at, :resend_available_at,
                       :resends_remaining)

  # In-memory only; never serialized into a session, a job or a response.
  Proof = Data.define(:challenge_id, :public_id, :purpose, :channel, :subject_type, :subject_id,
                      :destination_digest, :business_id)

  class NotConsumable < StandardError; end

  module_function

  # supersede_key: what a later issue for the same purpose supersedes (callers
  # pass the account-independent lookup key, e.g. the typed identifier); the
  # destination is always a supersede key too. Real and decoy challenges follow
  # exactly the same rule (audit H1).
  def issue(purpose:, channel:, destination:, locale:, subject: nil, business_id: nil, decoy: false, supersede_key: nil)
    purpose = purpose.to_s
    channel = channel.to_s
    raise ArgumentError, "unknown verification purpose" unless Challenge::PURPOSES.include?(purpose)
    return failure(:channel_unavailable) unless EncryptionReadiness.ready?
    return failure(:invalid_destination) unless CHANNEL_KINDS.key?(channel) && kind_matches?(channel, destination)
    # A decoy is never delivered, so only its shape matters.
    return failure(:invalid_destination) unless decoy || Messaging.deliverable?(channel, destination)
    return failure(:channel_unavailable) unless Messaging.available?(channel)

    challenge = create_challenge(purpose, channel, destination.to_s, locale, subject, business_id, decoy,
                                 supersede_key.presence || destination.to_s)
    enqueue_delivery(challenge)
    success(handle_for(challenge))
  end

  def resend(public_id:, purpose:, channel: nil)
    outcome = nil
    Challenge.transaction do
      challenge = Challenge.lock.find_by(public_id: public_id.to_s, purpose: purpose.to_s)
      outcome = resend_locked(challenge, channel&.to_s)
    end
    enqueue_delivery(outcome.record) if outcome.is_a?(Result) && outcome.ok? && outcome.record.is_a?(Challenge)
    outcome.ok? ? success(handle_for(outcome.record)) : outcome
  end

  def verify(public_id:, purpose:, otp_code:)
    code = normalize_code(otp_code)
    outcome = nil
    Challenge.transaction do
      challenge = Challenge.lock.find_by(public_id: public_id.to_s, purpose: purpose.to_s)
      outcome = verify_locked(challenge, code)
    end
    outcome
  end

  # Consumes a verified proof exactly once. Must run inside the caller's
  # transaction (the state change it authorizes commits with it). Returns the
  # canonical destination (e.g. the new contact of a contact change).
  def consume!(proof, purpose:)
    raise ArgumentError, "Verification.consume! must run inside the caller's transaction" unless Challenge.connection.transaction_open?
    raise NotConsumable, "proof purpose mismatch" unless proof.is_a?(Proof) && proof.purpose == purpose.to_s

    challenge = Challenge.lock.find_by(id: proof.challenge_id)
    unless challenge&.verified? && challenge.purpose == purpose.to_s && challenge.public_id == proof.public_id &&
           challenge.verified_at > Policy::PROOF_LIFETIME.ago
      raise NotConsumable, "proof is not consumable"
    end

    destination = challenge.destination
    challenge.finish!("consumed", consumed_at: Time.current)
    destination
  end

  # D16: cancels every open (pending or verified) challenge of a subject.
  def cancel_for_subject!(subject, reason:)
    Challenge.where(subject_type: subject.class.polymorphic_name, subject_id: subject.id, status: Challenge::OPEN)
             .update_all(status: "cancelled", cancel_reason: reason.to_s, destination: nil, updated_at: Time.current)
  end

  def handle(public_id:, purpose:)
    challenge = Challenge.find_by(public_id: public_id.to_s, purpose: purpose.to_s)
    challenge && handle_for(challenge)
  end

  # Whether a challenge of this purpose was issued to this subject (callers
  # refuse to act on another subject's challenge).
  def issued_to?(public_id:, purpose:, subject:)
    Challenge.exists?(public_id: public_id.to_s, purpose: purpose.to_s,
                      subject_type: subject.class.polymorphic_name, subject_id: subject.id)
  end

  def digest_destination(canonical) = Messaging.destination_digest(canonical)

  def kind_of(channel) = CHANNEL_KINDS.fetch(channel.to_s)

  # ── internals ─────────────────────────────────────────────────────────────

  def create_challenge(purpose, channel, destination, locale, subject, business_id, decoy, supersede_key)
    digest = Messaging.destination_digest(destination)
    key_digest = Messaging.destination_digest("supersede:#{supersede_key}")
    now    = Time.current
    attempts = 0
    begin
      Challenge.transaction do
        # Identical for real and decoy challenges (audit H1): any pending
        # challenge of this purpose with the same destination or supersede key
        # is superseded, so an older handle behaves the same on both paths.
        Challenge.where(purpose: purpose, status: "pending")
                 .where("destination_digest = ? OR supersede_key_digest = ?", digest, key_digest)
                 .update_all(status: "cancelled", cancel_reason: "superseded", destination: nil, updated_at: now)
        Challenge.create!(
          public_id: SecureRandom.uuid, purpose: purpose, channel: channel, destination_digest: digest,
          supersede_key_digest: key_digest,
          destination: decoy ? nil : destination, destination_hint: hint(destination),
          subject: decoy ? nil : subject, business_id: decoy ? nil : business_id,
          locale: locale.to_s.presence || I18n.default_locale.to_s,
          last_sent_at: now, code_expires_at: now + Policy.validity(channel), decoy: decoy
        )
      end
    rescue ActiveRecord::RecordNotUnique
      attempts += 1
      retry if attempts < 3
      raise
    end
  end

  def resend_locked(challenge, channel)
    now = Time.current
    return failure(:not_found) if challenge.nil?

    expire_if_over!(challenge, now)
    return failure(:not_found) unless challenge.pending?
    return failure(:resend_limit) if challenge.resends_count >= Policy::MAX_RESENDS

    available_at = challenge.resend_available_at
    return failure(:cooldown, retry_after: (available_at - now).ceil) if now < available_at

    new_channel = channel.presence || challenge.channel
    return failure(:invalid_channel) unless CHANNEL_KINDS.key?(new_channel) && kind_of(new_channel) == kind_of(challenge.channel)
    return failure(:channel_unavailable) unless Messaging.available?(new_channel)
    return failure(:channel_unavailable) unless challenge.decoy || Messaging.deliverable?(new_channel, challenge.destination)

    challenge.update!(channel: new_channel, resends_count: challenge.resends_count + 1, last_sent_at: now,
                      code_digest: nil, code_issued_at: nil, code_expires_at: now + Policy.validity(new_channel))
    success(challenge)
  end

  def verify_locked(challenge, code)
    now = Time.current
    return failure(:not_found) if challenge.nil?

    expire_if_over!(challenge, now)
    return failure(:locked) if challenge.status == "locked"
    return failure(:expired) if challenge.status == "expired"
    return failure(:invalid) unless challenge.pending?
    return failure(:expired) if challenge.code_expired?(now)

    attempts = challenge.attempts_count + 1
    if !challenge.decoy && challenge.code_digest.present? && code &&
       Codes.matches?(challenge, code)
      challenge.update!(status: "verified", verified_at: now, attempts_count: attempts)
      return success(proof_for(challenge))
    end

    if attempts >= Policy::MAX_ATTEMPTS
      challenge.finish!("locked", attempts_count: attempts)
      failure(:locked)
    else
      challenge.update!(attempts_count: attempts)
      failure(:invalid)
    end
  end

  def expire_if_over!(challenge, now)
    challenge.finish!("expired") if Challenge::OPEN.include?(challenge.status) && challenge.lifetime_over?(now)
  end

  # Arabic-Indic and Eastern Arabic-Indic digits are accepted; anything that is
  # not exactly CODE_LENGTH digits never matches.
  def normalize_code(value)
    digits = value.to_s.tr("٠١٢٣٤٥٦٧٨٩۰۱۲۳۴۵۶۷۸۹", "01234567890123456789").gsub(/[\s-]/, "")
    digits.match?(/\A\d{#{Policy::CODE_LENGTH}}\z/o) ? digits : nil
  end

  # Decoys are enqueued too (the job does nothing for them), so real and decoy
  # issues perform the same writes (audit L4) without artificial delays.
  def enqueue_delivery(challenge)
    DeliverCodeJob.perform_later(challenge.id)
  end

  def kind_matches?(channel, destination)
    value = destination.to_s
    kind_of(channel) == :email ? value.include?("@") : value.start_with?("+")
  end

  def hint(destination)
    value = destination.to_s
    if value.include?("@")
      local, domain = value.split("@", 2)
      "#{local[0]}•••@#{domain}"
    else
      # Fixed mask + last two digits only: identical whether the number was
      # typed nationally or internationally (real vs decoy parity).
      "••••••#{value.gsub(/\D/, '')[-2..]}"
    end
  end

  def handle_for(challenge)
    Handle.new(public_id: challenge.public_id, purpose: challenge.purpose, channel: challenge.channel,
               destination_hint: challenge.destination_hint, expires_at: challenge.code_expires_at,
               resend_available_at: challenge.resend_available_at, resends_remaining: challenge.resends_remaining)
  end

  def proof_for(challenge)
    Proof.new(challenge_id: challenge.id, public_id: challenge.public_id, purpose: challenge.purpose,
              channel: challenge.channel, subject_type: challenge.subject_type, subject_id: challenge.subject_id,
              destination_digest: challenge.destination_digest, business_id: challenge.business_id)
  end

  def success(record) = Result.new(ok: true, record: record)
  def failure(error, retry_after: nil) = Result.new(ok: false, error: error, retry_after: retry_after)

  private_class_method :create_challenge, :resend_locked, :verify_locked, :expire_if_over!, :normalize_code,
                       :enqueue_delivery, :kind_matches?, :hint,
                       :handle_for, :proof_for, :success, :failure
end

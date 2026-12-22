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
#
# Channel policy (owner-approved 2026-12-16, docs/architecture/otp_channel_fallback.md):
#   * phone codes go by WhatsApp by default; by SMS when WhatsApp is not
#     available (or not allowed for the destination's country) at the start;
#   * a definitive WhatsApp failure falls back to SMS automatically, on the
#     same challenge, once per send — never both channels at once, never while
#     WhatsApp is merely pending or slow, and never as a user resend;
#   * an immediate rejection reuses the code still in memory; a later
#     rejection (provider callback) invalidates the code and the SMS carries a
#     new one, so only one code is ever valid.
module Verification
  CHANNEL_KINDS = { "sms" => :phone, "whatsapp" => :phone, "email" => :email }.freeze
  DEFAULT_PHONE_CHANNEL = "whatsapp".freeze
  FALLBACK_CHANNELS = { "whatsapp" => "sms" }.freeze
  DELIVERY_STATES = %w[queued submitted delivered failed].freeze

  # Purposes that may answer with a decoy (anonymous starts): their handles
  # (and those of phone sign-in, see undisclosed?) never disclose delivery
  # progress, the delivery channel or the stored expiry,
  # and verify answers an expired code like a wrong one — any of these would
  # otherwise tell a real challenge from a decoy.
  UNDISCLOSED_DELIVERY_PURPOSES = %w[account_activation password_recovery].freeze

  # Opaque counters a caller binds to a challenge at issue and gets back in the
  # Proof (phone sign-in). Verification stores them and never interprets them.
  GENERATION_KEYS = %i[feature_generation business_generation user_generation].freeze

  Result = Struct.new(:ok, :record, :error, :retry_after, keyword_init: true) do
    def ok? = ok
  end

  # channel: the channel the challenge was started (or last resent) on.
  # delivery_state / delivery_channel: progress of the current code (masked
  # when undisclosed?: always "queued" and `channel`).
  Handle = Data.define(:public_id, :purpose, :channel, :destination_hint, :expires_at, :resend_available_at,
                       :resends_remaining, :delivery_state, :delivery_channel)

  # In-memory only; never serialized into a session, a job or a response.
  # channel: the channel the verified code was delivered on (SMS after a fallback).
  Proof = Data.define(:challenge_id, :public_id, :purpose, :channel, :subject_type, :subject_id,
                      :destination_digest, :business_id, :generations)

  # What a challenge was issued for (.binding_of): every value nil for a decoy.
  Binding = Data.define(:subject_type, :subject_id, :business_id, :generations)

  class NotConsumable < StandardError; end

  module_function

  # supersede_key: what a later issue for the same purpose supersedes (callers
  # pass the account-independent lookup key, e.g. the typed identifier); the
  # destination is always a supersede key too. Real and decoy challenges follow
  # exactly the same rule (audit H1).
  #
  # channel: optional. Blank means the default for the destination's kind
  # (phone: WhatsApp, or SMS when WhatsApp is unavailable; email: email).
  #
  # generations: GENERATION_KEYS => integers, required for a real phone sign-in
  # challenge (database CHECK), never stored for a decoy.
  def issue(purpose:, destination:, locale:, channel: nil, subject: nil, business_id: nil, decoy: false, supersede_key: nil,
            generations: nil)
    purpose = purpose.to_s
    raise ArgumentError, "unknown verification purpose" unless Challenge::PURPOSES.include?(purpose)
    return failure(:channel_unavailable) unless EncryptionReadiness.ready?

    requested = channel.to_s.presence
    kind = requested ? CHANNEL_KINDS[requested] : destination_kind(destination)
    return failure(:invalid_destination) unless kind && kind_matches?(kind, destination)

    channel = preferred_channel(kind, requested)
    quiet = purpose == "sign_in" && kind == :phone
    # A decoy is never delivered, so only its shape matters.
    delivery_channel = if decoy then channel
    elsif quiet then allowed_channel(channel, destination)
    else start_channel(channel, destination)
    end
    mirror_real_work(channel, destination) if decoy && quiet
    return failure(:invalid_destination) unless delivery_channel
    # Phone sign-in asks about the channel it answers with, so real and decoy
    # starts do the same work; the delivery job checks the one it uses.
    return failure(:channel_unavailable) unless Messaging.available?(quiet ? channel : delivery_channel)

    challenge = create_challenge(purpose, channel, delivery_channel, destination.to_s, locale, subject, business_id,
                                 decoy, supersede_key.presence || destination.to_s, decoy ? nil : generations)
    enqueue_delivery(challenge)
    success(handle_for(challenge))
  end

  # deliver: false — the same update, answer and enqueued job, but nothing is
  # sent (the caller knows the challenge can no longer succeed and must not
  # say so).
  def resend(public_id:, purpose:, channel: nil, deliver: true)
    outcome = nil
    Challenge.transaction do
      challenge = Challenge.lock.find_by(public_id: public_id.to_s, purpose: purpose.to_s)
      outcome = resend_locked(challenge, channel&.to_s, deliver)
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

  # Ends a proof that must not be consumed. Like consume!, inside the caller's
  # transaction; a proof that is no longer verified is left as it is.
  def cancel_proof!(proof, reason:)
    raise ArgumentError, "Verification.cancel_proof! must run inside the caller's transaction" unless Challenge.connection.transaction_open?

    challenge = Challenge.lock.find_by(id: proof.challenge_id, public_id: proof.public_id)
    challenge.finish!("cancelled", cancel_reason: reason.to_s) if challenge&.verified?
  end

  # The subject and generations a challenge was issued with, or nil when there
  # is no such challenge. One SELECT, no lock.
  def binding_of(public_id:, purpose:)
    challenge = Challenge.find_by(public_id: public_id.to_s, purpose: purpose.to_s)
    challenge && Binding.new(subject_type: challenge.subject_type, subject_id: challenge.subject_id,
                             business_id: challenge.business_id, generations: generations_of(challenge))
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

  # Read-only status of a challenge (API status reads): one SELECT, no lock,
  # no write, no delivery — a lifetime that is over is reported, not recorded.
  # expires_at is null while no code is usable (disclosing purposes).
  # Errors follow verify: :locked, :expired (challenge lifetime), and
  # :not_found for anything unknown or no longer pending (cancelled,
  # superseded, verified, consumed). Real and decoy challenges take exactly
  # the same path. Callers check ownership first (subject-bound purposes).
  def status(public_id:, purpose:)
    challenge = Challenge.find_by(public_id: public_id.to_s, purpose: purpose.to_s)
    return failure(:not_found) if challenge.nil?
    return failure(:locked) if challenge.status == "locked"
    return failure(:expired) if challenge.status == "expired" ||
                                (Challenge::OPEN.include?(challenge.status) && challenge.lifetime_over?)
    return failure(:not_found) unless challenge.pending?

    handle = handle_for(challenge)
    # No usable code right now (being replaced after a failure, being retried,
    # not generated yet, or failed): never answer a dead code's expiry. Only
    # where delivery progress is disclosed — a decoy never has a code.
    no_code = !undisclosed?(challenge) && challenge.code_digest.nil?
    success(no_code ? handle.with(expires_at: nil) : handle)
  end

  # Whether a challenge of this purpose was issued to this subject (callers
  # refuse to act on another subject's challenge).
  def issued_to?(public_id:, purpose:, subject:)
    Challenge.exists?(public_id: public_id.to_s, purpose: purpose.to_s,
                      subject_type: subject.class.polymorphic_name, subject_id: subject.id)
  end

  def digest_destination(canonical) = Messaging.destination_digest(canonical)

  def kind_of(channel) = CHANNEL_KINDS.fetch(channel.to_s)

  # The channel a start or resend uses for an identifier kind (:phone /
  # :email), account-independent: an explicit SMS or email request is kept; a
  # blank or WhatsApp request gets WhatsApp when it is available, else SMS.
  def preferred_channel(kind, requested = nil)
    return "email" if kind.to_sym == :email
    return "sms" if requested.to_s == "sms"

    Messaging.available?(DEFAULT_PHONE_CHANNEL) ? DEFAULT_PHONE_CHANNEL : "sms"
  end

  # ── internals ─────────────────────────────────────────────────────────────

  # Whether a code for this destination could go out at all when `channel` is
  # asked for. Country rules only, no query.
  def deliverable?(channel, destination) = !allowed_channel(channel, destination).nil?

  # The channel itself or its fallback, whichever the destination's country allows.
  def allowed_channel(channel, destination)
    [ channel, FALLBACK_CHANNELS[channel] ].compact.find { |candidate| Messaging.deliverable?(candidate, destination) }
  end

  # The channel the first code goes out on for a real destination: the
  # preferred channel when the destination's country is allowed on it,
  # otherwise its fallback channel when that one is allowed and available
  # (C: "WhatsApp unavailable before starting → SMS directly"); nil when the
  # destination cannot be delivered to.
  def start_channel(channel, destination)
    return channel if Messaging.deliverable?(channel, destination)

    fallback = FALLBACK_CHANNELS[channel]
    fallback if fallback && Messaging.deliverable?(fallback, destination) && Messaging.available?(fallback)
  end

  # Phone sign-in decoys (§6.1 symmetric work, measured by §15.3): the in-memory
  # work a real start does and a decoy skips — the channel routing and the
  # encryption of the stored destination — done on the typed number and
  # discarded. Nothing is stored, sent or queried.
  def mirror_real_work(channel, destination)
    allowed_channel(channel, destination)
    Challenge.type_for_attribute(:destination).serialize(destination.to_s)
    nil
  end

  def create_challenge(purpose, channel, delivery_channel, destination, locale, subject, business_id, decoy, supersede_key,
                       generations)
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
          delivery_channel: delivery_channel, delivery_state: "queued",
          supersede_key_digest: key_digest,
          destination: decoy ? nil : destination, destination_hint: hint(destination),
          subject: decoy ? nil : subject, business_id: decoy ? nil : business_id,
          locale: locale.to_s.presence || I18n.default_locale.to_s,
          # The channel that will carry the code decides its validity (WhatsApp
          # requested but unavailable → SMS, whose window is shorter).
          last_sent_at: now, code_expires_at: now + Policy.validity(delivery_channel, purpose), decoy: decoy,
          **(generations || {}).slice(*GENERATION_KEYS)
        )
      end
    rescue ActiveRecord::RecordNotUnique
      attempts += 1
      retry if attempts < 3
      raise
    end
  end

  def resend_locked(challenge, channel, deliver)
    now = Time.current
    return failure(:not_found) if challenge.nil?

    expire_if_over!(challenge, now)
    return failure(:not_found) unless challenge.pending?
    return failure(:resend_limit) if challenge.resends_count >= Policy::MAX_RESENDS

    available_at = challenge.resend_available_at
    return failure(:cooldown, retry_after: (available_at - now).ceil) if now < available_at

    requested = channel.presence || challenge.channel
    return failure(:invalid_channel) unless CHANNEL_KINDS.key?(requested) && kind_of(requested) == kind_of(challenge.channel)

    new_channel = preferred_channel(kind_of(requested), requested)
    if phone_sign_in?(challenge)
      # Answers as a decoy does, whatever the number's country allows: a code
      # that cannot be delivered is simply not sent.
      delivery_channel = deliver && !challenge.decoy ? allowed_channel(new_channel, challenge.destination) : new_channel
      deliver &&= !delivery_channel.nil?
      delivery_channel ||= new_channel
      return failure(:channel_unavailable) unless Messaging.available?(new_channel)
    else
      delivery_channel = challenge.decoy ? new_channel : start_channel(new_channel, challenge.destination)
      return failure(:channel_unavailable) unless delivery_channel && Messaging.available?(delivery_channel)
    end

    # A user resend starts a new send: its own WhatsApp → SMS fallback allowance.
    challenge.update!(channel: new_channel, resends_count: challenge.resends_count + 1, last_sent_at: now,
                      code_digest: nil, code_issued_at: nil, code_expires_at: now + Policy.validity(delivery_channel, challenge.purpose),
                      delivery_channel: delivery_channel, delivery_state: deliver ? "queued" : "failed", fallback_at: nil, fallback_reason: nil)
    success(challenge)
  end

  def verify_locked(challenge, code)
    now = Time.current
    return failure(:not_found) if challenge.nil?

    expire_if_over!(challenge, now)
    return failure(:locked) if challenge.status == "locked"
    return failure(:expired) if challenge.status == "expired"
    return failure(:invalid) unless challenge.pending?

    # An expired code never verifies. Where account existence must stay hidden
    # (activation, recovery, phone sign-in; owner decision 2026-12-21) it is answered exactly
    # like a wrong code — :invalid, counted, locking at MAX_ATTEMPTS — because
    # a real code's expiry differs from a decoy's (job timing, late fallback).
    # Other purposes keep :expired, uncounted. The challenge lifetime above
    # still answers :expired for every purpose.
    code_expired = challenge.code_expired?(now)
    return failure(:expired) if code_expired && !undisclosed?(challenge)

    attempts = challenge.attempts_count + 1
    if !code_expired && !challenge.decoy && challenge.code_digest.present? && code &&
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

  def kind_matches?(kind, destination)
    value = destination.to_s
    kind == :email ? value.include?("@") : value.start_with?("+")
  end

  def destination_kind(destination) = destination.to_s.include?("@") ? :email : :phone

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

  # Disclosing purposes answer the stored, authoritative expiry of the current
  # code (it changes when a fallback replaces the code). Undisclosed purposes
  # (activation, recovery) answer an account-independent expiry instead: the
  # stored one differs between real and decoy challenges (a decoy is never
  # delivered, so the job or a fallback never touch it) and would
  # reveal that the account exists.
  def handle_for(challenge)
    disclose = !undisclosed?(challenge)
    Handle.new(public_id: challenge.public_id, purpose: challenge.purpose, channel: challenge.channel,
               destination_hint: challenge.destination_hint,
               expires_at: disclose ? challenge.code_expires_at : undisclosed_expires_at(challenge),
               resend_available_at: challenge.resend_available_at, resends_remaining: challenge.resends_remaining,
               delivery_state: disclose ? challenge.current_delivery_state : "queued",
               delivery_channel: disclose ? (challenge.delivery_channel || challenge.channel) : challenge.channel)
  end

  # The last send time plus the shortest validity of any channel of the code's
  # kind (phone: SMS 5 minutes; email: email). Identical for real and decoy
  # challenges (same send time, channel and purpose) and never later than a
  # real code's expiry: every code is generated at or after the send, with at
  # least that validity — whatever WhatsApp, SMS or a fallback did.
  def undisclosed_expires_at(challenge)
    kind = kind_of(challenge.channel)
    shortest = CHANNEL_KINDS.filter_map { |channel, k| Policy.validity(channel, challenge.purpose) if k == kind }.min
    challenge.last_sent_at + shortest
  end

  # Anonymous starts that answer some callers with a decoy. Phone sign-in shares
  # its purpose with email sign-in, which has no decoys and keeps disclosing.
  def undisclosed?(challenge)
    UNDISCLOSED_DELIVERY_PURPOSES.include?(challenge.purpose) || phone_sign_in?(challenge)
  end

  def phone_sign_in?(challenge) = challenge.purpose == "sign_in" && kind_of(challenge.channel) == :phone

  def generations_of(challenge) = GENERATION_KEYS.index_with { |key| challenge.public_send(key) }

  def proof_for(challenge)
    Proof.new(challenge_id: challenge.id, public_id: challenge.public_id, purpose: challenge.purpose,
              channel: challenge.delivery_channel || challenge.channel,
              subject_type: challenge.subject_type, subject_id: challenge.subject_id,
              destination_digest: challenge.destination_digest, business_id: challenge.business_id,
              generations: generations_of(challenge))
  end

  def success(record) = Result.new(ok: true, record: record)
  def failure(error, retry_after: nil) = Result.new(ok: false, error: error, retry_after: retry_after)

  private_class_method :create_challenge, :mirror_real_work, :start_channel, :allowed_channel, :destination_kind, :resend_locked, :verify_locked, :expire_if_over!, :normalize_code,
                       :enqueue_delivery, :kind_matches?, :hint,
                       :handle_for, :undisclosed_expires_at, :undisclosed?, :phone_sign_in?, :generations_of, :proof_for, :success, :failure
end

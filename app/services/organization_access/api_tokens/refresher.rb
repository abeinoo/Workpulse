module OrganizationAccess
  module ApiTokens
    # Refresh-token rotation (design §6.3–6.4, decision T-2).
    #
    # Lock order: refresh token row, then its session — the only order for
    # these tables. An unused token is exchanged once: it is marked used, the
    # next generation and a new access token are issued, the idle expiry is
    # extended (never past the absolute expiry), and the issued pair is kept
    # AR-encrypted on the used row for the 10-second grace window.
    # A used token presented again:
    #   * within 10 seconds → the SAME previous result is returned (T-2);
    #   * later → reuse: the whole session (only this device) is revoked and a
    #     durable security audit entry is recorded after commit.
    class Refresher
      Outcome = Data.define(:pair, :reuse)

      def call(refresh_token:, ip: nil)
        token = refresh_token.to_s
        return nil unless token.start_with?(REFRESH_PREFIX) && token.length <= 100

        outcome = nil
        ApiRefreshToken.transaction do
          row = ApiRefreshToken.lock.find_by(token_digest: ApiTokens.digest(token))
          next if row.nil?

          session = ApiSession.lock.find(row.api_session_id)
          outcome = exchange(row, session, ip)
        end
        record_reuse(outcome.reuse) if outcome&.reuse
        outcome&.pair
      end

      private

      def exchange(row, session, ip)
        now = Time.current
        user = session.user
        return nil unless usable?(row, session, user, now)
        return replay_or_reuse(row, session, user, now) if row.used_at

        session.update!(idle_expires_at: [ now + IDLE_TTL, session.absolute_expires_at ].min,
                        last_used_at: now, last_used_ip: ip)
        pair = TokenPair.create!(session, generation: row.generation + 1, now: now)
        next_row = ApiRefreshToken.find_by!(api_session_id: session.id, generation: row.generation + 1)
        ApiRefreshToken.where(api_session_id: session.id).where.not(replay_payload: nil)
                       .update_all(replay_payload: nil)
        row.update!(used_at: now, replaced_by: next_row, replay_payload: serialize(pair))
        Outcome.new(pair: pair, reuse: nil)
      end

      def usable?(row, session, user, now)
        row.expires_at > now && session.live?(now) && user&.active_for_authentication? &&
          session.business_id == user.business_id &&
          ActiveSupport::SecurityUtils.secure_compare(session.credential_fingerprint, ApiTokens.fingerprint(user))
      end

      def replay_or_reuse(row, session, user, now)
        if row.used_at > now - REFRESH_GRACE && row.replay_payload.present?
          return Outcome.new(pair: deserialize(row.replay_payload, session), reuse: nil)
        end

        # Past the grace window: the payload is never served again (audit M2);
        # reuse below also clears every payload of the session.
        row.update_columns(replay_payload: nil) if row.replay_payload.present?

        ApiSession.where(id: session.id, revoked_at: nil)
                  .update_all(revoked_at: now, revoked_reason: "refresh_reuse", updated_at: now)
        ApiRefreshToken.where(api_session_id: session.id).update_all(replay_payload: nil)
        latest = ApiRefreshToken.where(api_session_id: session.id).maximum(:generation)
        Outcome.new(pair: nil, reuse: { user: user, session: session, presented: row.generation, latest: latest })
      end

      def serialize(pair)
        { "access_token" => pair.access_token, "access_token_expires_at" => pair.access_token_expires_at.iso8601(6),
          "refresh_token" => pair.refresh_token, "refresh_token_expires_at" => pair.refresh_token_expires_at.iso8601(6) }.to_json
      end

      def deserialize(payload, session)
        data = JSON.parse(payload)
        Pair.new(access_token: data["access_token"], access_token_expires_at: Time.zone.parse(data["access_token_expires_at"]),
                 refresh_token: data["refresh_token"], refresh_token_expires_at: Time.zone.parse(data["refresh_token_expires_at"]),
                 session: session)
      end

      # Never lost silently (Audit::DurableEntry refuses to run in a transaction).
      def record_reuse(reuse)
        Audit::DurableEntry.record(actor: reuse[:user], auditable: reuse[:session], action: "api_session_refresh_reuse",
                                   changes: {}, metadata: { session: reuse[:session].public_id,
                                                            presented_generation: reuse[:presented], latest_generation: reuse[:latest] })
      rescue StandardError => e
        Rails.error.report(e.class.new("api refresh reuse audit failed"), handled: true,
                                                                          context: { api_session: reuse[:session].public_id })
      end
    end
  end
end

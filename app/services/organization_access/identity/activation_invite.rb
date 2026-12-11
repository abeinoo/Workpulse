module OrganizationAccess
  module Identity
    # An administrator sends a pending (passwordless) employee the link to the
    # activation page (D5). The message carries no secret — the employee proves
    # possession of the contact on the page with a one-time code. At most 3
    # invites per account per day; audited.
    class ActivationInvite
      include AuditLoggable

      TEMPLATE  = "activation_invite".freeze
      CATEGORY  = "invitation".freeze
      DAILY_CAP = 3

      Result = Struct.new(:ok, :error, keyword_init: true) { def ok? = ok }

      def call(actor:, user_id:, kind:, channel:, activation_url:)
        user = User.where(business_id: actor.business_id).find(user_id)
        kind = kind.to_s
        return failure(:unavailable) unless Flags.enabled?(:account_activation, business: user.business)
        return failure(:not_pending) unless user.active? && user.pending_activation?
        return failure(:invalid_kind) unless User::CONTACT_KINDS.include?(kind) && user.public_send(kind).present?

        destination = Destination.canonical(user.public_send(kind), business: user.business)
        return failure(:undeliverable) if destination.nil?
        return failure(:invalid_channel) unless Destination.channels_for_kind(Destination.kind_of(destination)).include?(channel.to_s)
        return failure(:daily_limit) if invites_today(user) >= DAILY_CAP

        delivery = Messaging.deliver(channel: channel, destination: destination, template: TEMPLATE, category: CATEGORY,
                                     locale: user.preferred_locale.presence || user.business.default_locale.presence || I18n.default_locale,
                                     business_id: user.business_id,
                                     variables: { business: user.business.name, url: activation_url })
        return failure(:delivery_failed) unless delivery.sent?

        log_audit(actor: actor, auditable: user, action: "activation_invite_sent",
                  metadata: { kind: kind, channel: channel.to_s })
        Result.new(ok: true)
      end

      private

      def invites_today(user)
        User::CONTACT_KINDS.sum do |kind|
          value = user.public_send(kind)
          canonical = value.present? && Destination.canonical(value, business: user.business)
          next 0 unless canonical

          Messaging.recent_attempts(destination: canonical, category: CATEGORY, since: 1.day.ago)
        end
      end

      def failure(error) = Result.new(ok: false, error: error)
    end
  end
end

module Api
  module V1
    # The public business directory (business discovery, 2026-12-25): search
    # every active business by name, and show its logo. Anonymous; public
    # fields only (OrganizationAccess::BusinessDirectory). Rate limited per IP.
    class BusinessDirectoryController < BaseController
      include ActiveStorage::Streaming

      standard_api_contract!
      skip_before_action :authenticate_user!
      skip_api_authorization_check :index, :logo,
                                   reason: "public business directory: approved public business fields only, no record access"

      DIRECTORY = OrganizationAccess::BusinessDirectory

      # Debounced typing sends a search every few keystrokes; a salon branch
      # shares one internet address.
      rate_limit to: 120, within: 15.minutes, only: :index, name: "api-business-directory-ip",
                 with: -> { render_rate_limited(retry_after: 15.minutes) }, store: Api::RateLimitStore
      rate_limit to: 600, within: 15.minutes, only: :logo, name: "api-business-directory-logo-ip",
                 with: -> { render_rate_limited(retry_after: 15.minutes) }, store: Api::RateLimitStore

      def index
        query = DIRECTORY.normalize_query(params[:q])
        if query.nil?
          message = I18n.t("api.business_directory.query_too_short", count: DIRECTORY::MIN_QUERY)
          return render_api_error(:validation_failed, message: message,
                                                      details: [ { field: "q", code: "too_short", message: message } ])
        end

        businesses, pagination = paginate(DIRECTORY.search(query), default_per_page: 20, max_per_page: 50)
        data = DIRECTORY.entries(businesses).map do |entry|
          { id: entry.public_id, name: entry.name, branch_count: entry.branch_count,
            accepting_requests: entry.accepting_requests,
            logo_url: (api_v1_business_directory_logo_path(entry.public_id) if entry.logo) }
        end
        response.headers["Cache-Control"] = "no-store"
        render_api_success(data, meta: { pagination: pagination })
      end

      def logo
        business = DIRECTORY.find(params[:id])
        return render_api_error(:not_found) unless business && DIRECTORY.public_logo?(business)

        response.headers["Cache-Control"]           = "public, max-age=300"
        response.headers["X-Content-Type-Options"]  = "nosniff"
        response.headers["Content-Security-Policy"] = "default-src 'none'; sandbox"
        send_blob_stream business.logo.blob, disposition: :inline
      end
    end
  end
end

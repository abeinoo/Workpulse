module OrganizationAccess
  # The public business directory: how someone who wants to join a business
  # finds it without an invite link (business discovery, 2026-12-25).
  #
  # Every active business is listed, also those not accepting join requests
  # (`accepting_requests` says which: JoinRequestIntake.accepting?, the same
  # rule validate and submit enforce). Only these public fields leave this
  # module: an opaque business id, the display name, whether a logo exists,
  # the number of active branches, and accepting_requests. Nothing about
  # employees, contacts, owners or configuration.
  #
  # The id is a signed id (purpose-scoped, unforgeable): a client can name only
  # a business the directory itself returned, never iterate database ids.
  # Searching needs at least MIN_QUERY characters, so the endpoint answers
  # questions about names rather than handing out the tenant list.
  module BusinessDirectory
    PURPOSE   = :business_directory
    MIN_QUERY = 2
    MAX_QUERY = 100
    # Raster only: an SVG logo could carry script, and the logo is served from
    # the app's own origin.
    LOGO_CONTENT_TYPES = %w[image/jpeg image/png image/webp].freeze

    Entry = Data.define(:public_id, :name, :logo, :branch_count, :accepting_requests)

    module_function

    # The query as searched, or nil when too short to search.
    def normalize_query(raw)
      query = raw.to_s.squish
      return nil if query.length < MIN_QUERY

      query[0, MAX_QUERY]
    end

    # Active businesses whose name contains the query, by name then id.
    def search(query)
      pattern = "%#{ActiveRecord::Base.sanitize_sql_like(query)}%"
      Business.where(active: true).where("businesses.name ILIKE ?", pattern)
              .order(Arel.sql("LOWER(businesses.name)"), :id)
    end

    # One page of businesses as public entries (two queries for the page: the
    # branch counts and the logo attachments, never one per business).
    def entries(businesses)
      businesses = businesses.includes(logo_attachment: :blob).to_a
      counts = Branch.active.where(business_id: businesses.map(&:id)).group(:business_id).count
      businesses.map do |business|
        Entry.new(public_id: public_id(business), name: business.name,
                  logo: public_logo?(business), branch_count: counts.fetch(business.id, 0),
                  accepting_requests: JoinRequestIntake.accepting?(business))
      end
    end

    def public_id(business) = business.signed_id(purpose: PURPOSE)

    # The active business a directory id names, or nil (unknown, tampered,
    # or deactivated since it was listed).
    def find(public_id)
      return nil if public_id.blank? || public_id.to_s.length > 200

      business = Business.find_signed(public_id.to_s, purpose: PURPOSE)
      business if business&.active?
    end

    def public_logo?(business)
      business.logo.attached? && LOGO_CONTENT_TYPES.include?(business.logo.blob.content_type)
    end
  end
end

module Api
  module V1
    # A branch (location) of the caller's business, for /api/v1/branches.
    # Coordinates are decimal strings (never floats).
    class BranchSerializer
      def self.one(branch) = new(branch).as_json
      def self.many(branches) = branches.map { |branch| one(branch) }

      def initialize(branch)
        @branch = branch
      end

      def as_json
        {
          id:                  @branch.id,
          name:                @branch.name,
          branch_type:         @branch.branch_type,
          active:              @branch.active?,
          address:             @branch.address,
          phone_number:        @branch.phone_number,
          geolocation_enabled: @branch.geolocation_enabled?,
          latitude:            @branch.latitude&.to_s,
          longitude:           @branch.longitude&.to_s,
          radius_meters:       @branch.radius_meters,
          created_at:          @branch.created_at.iso8601,
          updated_at:          @branch.updated_at.iso8601
        }
      end
    end
  end
end

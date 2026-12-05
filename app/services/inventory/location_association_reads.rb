module Inventory
  # The D1 switch (config/initializers/inventory_location_association_reads.rb):
  # whether readers resolve a warehouse's Location through the association
  # (associated_branch_id, canonical after P0 + P1) or, while it is off, keep
  # the legacy ownership reading (kind "branch" + branch_id). The one place a
  # reader asks — so turning the switch on is a configuration change, and
  # every gated reader can be found by searching for this constant.
  module LocationAssociationReads
    def self.enabled? = Rails.configuration.x.inventory.location_association_reads == true
  end
end

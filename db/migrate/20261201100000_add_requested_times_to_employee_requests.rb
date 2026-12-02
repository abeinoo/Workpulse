# Fingerprint correction requests capture the whole shift as the employee
# remembers it: the requested attendance and departure clock times ("HH:MM")
# against the work date (requested_for_date). The punch the correction applies
# is still the one the correction type targets (proposed_date / proposed_time,
# derived from these with OvernightShift). Nullable: requests submitted before
# this change carry only proposed_date / proposed_time.
class AddRequestedTimesToEmployeeRequests < ActiveRecord::Migration[8.1]
  def change
    add_column :employee_requests, :requested_check_in_time,  :string
    add_column :employee_requests, :requested_check_out_time, :string
  end
end

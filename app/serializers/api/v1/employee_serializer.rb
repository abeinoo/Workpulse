module Api
  module V1
    # An employee's work profile for /api/v1/employees. Deliberately limited to
    # what the employee list and profile header show: no identity numbers or
    # documents, no date of birth, address or emergency contact, no salary
    # (salary has its own endpoints and permissions).
    class EmployeeSerializer
      # current_branches: { user_id => [Branch] } for the page, resolved once.
      def self.many(users, current_branches:)
        users.map { |user| new(user, branches: current_branches.fetch(user.id, [])).as_json }
      end

      def self.one(user, branches:) = new(user, branches: branches).as_json

      def initialize(user, branches:)
        @user     = user
        @branches = branches
      end

      def as_json
        {
          id:                  @user.id,
          first_name:          @user.first_name,
          last_name:           @user.last_name,
          full_name:           @user.full_name,
          employee_code:       @user.employee_code,
          email:               @user.email,
          phone_number:        @user.phone_number,
          job_title:           @user.job_title,
          department:          @user.department && { id: @user.department.id, name: @user.department.name },
          employment_type:     @user.employment_type,
          hire_date:           @user.hire_date&.iso8601,
          employment_ended_on: @user.employment_ended_on&.iso8601,
          active:              @user.active?,
          # Every branch the employee is assigned to today (a floating employee
          # may have several).
          current_branches:    @branches.map { |branch| { id: branch.id, name: branch.name } }
        }
      end
    end
  end
end

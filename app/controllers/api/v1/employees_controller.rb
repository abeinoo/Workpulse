module Api
  module V1
    # Employees (read) — the Employees list and profile header.
    # List: UserPolicy::Scope (view_employees within its data scope; without it,
    # only the caller). Show: UserPolicy#show? (own record, or view_employees
    # and the employee inside that scope). Another business's user is a 404.
    class EmployeesController < BaseController
      standard_api_contract!

      LIST_QUERY = Api::ListQuery.new(
        filters: {
          department_id: { column: User.arel_table[:department_id], type: :integer },
          employment_type: { column: User.arel_table[:employment_type], type: :enum,
                             values: User::EMPLOYMENT_TYPES }
        },
        sorts: {
          "name"      => User.arel_table[:first_name],
          "hire_date" => User.arel_table[:hire_date]
        },
        default_sort: "name",
        tiebreaker:   User.arel_table[:id],
        search:       [ User.arel_table[:first_name], User.arel_table[:last_name], User.arel_table[:employee_code] ]
      )

      STATUSES = %w[active inactive all].freeze

      def index
        authorize User
        status = params[:status].presence || "active"
        return render_api_error(:bad_request, message: I18n.t("api.errors.bad_request")) unless STATUSES.include?(status)

        users = policy_scope(User).includes(:department)
        users = users.where(active: status == "active") unless status == "all"
        users = LIST_QUERY.apply(users, params)
        users, pagination = paginate_if_requested(users)
        users = users.to_a

        render_api_success(EmployeeSerializer.many(users, current_branches: current_branches(users)),
                           meta: pagination ? { pagination: pagination } : {})
      end

      def show
        employee = User.where(business_id: current_user.business_id).find(params[:id])
        authorize employee
        render_api_success(EmployeeSerializer.one(employee, branches: current_branches([ employee ]).fetch(employee.id, [])))
      end

      # Writes go through OrganizationAccess::SaveEmployee — the web Employees
      # form's path — with exactly the attribute tiers UserPolicy permits the
      # caller for this employee. File attachments (photos, ID images) are
      # web-only; `active` changes only through activate / deactivate.
      def create
        employee = OrganizationAccess::Accounts.build(business_id: current_user.business_id)
        authorize employee
        save(employee, status: :created)
      end

      def update
        employee = User.where(business_id: current_user.business_id).find(params[:id])
        authorize employee
        save(employee)
      end

      def activate   = change_status(true)
      def deactivate = change_status(false)

      private

      NOT_IN_API = %i[active profile_photo national_id_front national_id_back
                      remove_profile_photo remove_national_id_front remove_national_id_back].freeze

      def save(employee, status: :ok)
        permitted = policy(employee).permitted_attributes - NOT_IN_API
        attributes = params.require(:employee).permit(*permitted)
        result = OrganizationAccess::SaveEmployee.call(actor: current_user, user: employee, attributes: attributes)
        return render_validation_errors(result.record) unless result.ok?

        render_api_success(EmployeeSerializer.one(employee, branches: current_branches([ employee ]).fetch(employee.id, [])),
                           status: status)
      end

      # The web screen's toggle (Accounts.toggle_active!: row lock, sessions and
      # tokens revoked on deactivation), made explicit: asking for the state the
      # employee is already in is a 409. Never the owner or oneself
      # (UserPolicy#toggle_active?).
      def change_status(active)
        employee = User.where(business_id: current_user.business_id).find(params[:id])
        authorize employee, :toggle_active?
        return render_api_error(:conflict) if employee.active? == active

        OrganizationAccess::Accounts.toggle_active!(actor: current_user, user: employee)
        render_api_success(EmployeeSerializer.one(employee.reload, branches: current_branches([ employee ]).fetch(employee.id, [])))
      end

      # { user_id => [Branch] } — the branches of each employee's shift
      # assignments active on today's business date, in one query for the page.
      def current_branches(users)
        return {} if users.empty?

        today = BusinessDay.current(context: current_user.business)
        ShiftAssignment.active_on(today).where(user_id: users.map(&:id)).includes(:branch).to_a
                       .group_by(&:user_id)
                       .transform_values { |assignments| assignments.map(&:branch).compact.uniq.sort_by(&:name) }
      end
    end
  end
end

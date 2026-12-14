module Api
  module V1
    # Departments of the business — the Departments admin screen's workflows
    # (DepartmentPolicy: manage_evaluation_templates or manage_settings).
    # Deactivation (active: false) is the normal lifecycle; DELETE removes a
    # department only when nothing depends on it (as on the web screen).
    class DepartmentsController < BaseController
      standard_api_contract!

      LIST_QUERY = Api::ListQuery.new(
        filters:      { active: { column: Department.arel_table[:active], type: :boolean } },
        sorts:        { "name" => Department.arel_table[:name] },
        default_sort: "name",
        tiebreaker:   Department.arel_table[:id],
        search:       [ Department.arel_table[:name] ]
      )

      before_action :set_department, only: %i[show update destroy]

      def index
        authorize Department
        departments = LIST_QUERY.apply(policy_scope(Department), params)
        departments, pagination = paginate_if_requested(departments)
        render_api_success(departments.map { ReferenceDataSerializer.department(_1) },
                           meta: pagination ? { pagination: pagination } : {})
      end

      def show
        authorize @department
        render_api_success(ReferenceDataSerializer.department(@department))
      end

      def create
        department = current_user.business.departments.build(department_params)
        authorize department
        return render_validation_errors(department) unless department.save

        render_api_success(ReferenceDataSerializer.department(department), status: :created)
      end

      def update
        authorize @department
        return render_validation_errors(@department) unless @department.update(department_params)

        render_api_success(ReferenceDataSerializer.department(@department))
      end

      def destroy
        authorize @department
        unless @department.destroy
          return render_api_error(:business_rule_violation, message: @department.errors.full_messages.to_sentence)
        end

        render_api_success({ id: @department.id, deleted: true })
      end

      private

      def set_department
        @department = policy_scope(Department).find(params[:id])
      end

      def department_params
        params.require(:department).permit(:name, :active)
      end
    end
  end
end

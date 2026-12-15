module Performance
  # The criteria an observation of `employee` may use: the active criteria of
  # the active evaluation template of the employee's department — nothing else.
  # No cross-department fallback: an employee with no department (or no active
  # template) gets an empty list, and the form blocks creation. Shared by the
  # web form and /api/v1.
  module ObservationCriteria
    module_function

    def for(employee)
      template = employee&.department&.evaluation_templates&.active&.ordered&.first
      template ? template.active_criteria : EvaluationCriterion.none
    end
  end
end

module Api
  module V1
    # Business reference data for /api/v1: departments, job titles, holidays.
    module ReferenceDataSerializer
      module_function

      def department(record)
        { id: record.id, name: record.name, active: record.active?,
          created_at: record.created_at.iso8601, updated_at: record.updated_at.iso8601 }
      end

      def job_title(record)
        { id: record.id, name: record.name, active: record.active?,
          created_at: record.created_at.iso8601, updated_at: record.updated_at.iso8601 }
      end

      def holiday(record)
        { id: record.id, date: record.date.iso8601, name: record.name, kind: record.kind,
          created_at: record.created_at.iso8601, updated_at: record.updated_at.iso8601 }
      end
    end
  end
end

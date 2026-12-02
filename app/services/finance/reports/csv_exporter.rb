require "csv"

module Finance
  module Reports
    # Renders any report Table to CSV. Prefixed with a UTF-8 BOM so Excel opens
    # Arabic/encoded content correctly. Money columns are emitted as plain numbers.
    class CsvExporter
      BOM = "﻿".freeze

      def initialize(table)
        @table = table
      end

      def to_csv
        BOM + CSV.generate do |csv|
          csv << @table.columns.map(&:label)
          @table.rows.each { |row| csv << @table.columns.map { |c| row[c.key] } }
          csv << @table.columns.map { |c| @table.unallocated[c.key] } if @table.unallocated?
          csv << line_values(@table.non_sales) if @table.non_sales?
          csv << totals_row if @table.totals?
        end
      end

      private

      # A consolidated line: columns it deliberately does not carry are blank.
      def line_values(line)
        excluded = Array(line[:excluded])
        @table.columns.map { |c| excluded.include?(c.key) ? nil : line[c.key] }
      end

      def totals_row
        @table.columns.each_with_index.map do |col, i|
          next @table.totals[col.key] if @table.totals.key?(col.key)

          i.zero? ? I18n.t("finance.reports.total") : nil
        end
      end
    end
  end
end

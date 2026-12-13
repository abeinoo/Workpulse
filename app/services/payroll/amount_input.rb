module Payroll
  # Reads a money amount sent to the JSON API as an exact decimal: a positive
  # number with at most two decimal places that fits the payroll money columns
  # (decimal(12, 2)), never parsed through Float arithmetic. Returns nil when
  # the value is not one, so the caller can refuse it before writing anything
  # (an over-precise value is refused, never silently rounded by the column).
  module AmountInput
    MAX = BigDecimal("9999999999.99")

    module_function

    def parse(raw)
      return nil unless raw.is_a?(String) || raw.is_a?(Numeric)

      amount = BigDecimal(raw.to_s.strip)
      return nil unless amount.finite? && amount.positive? && amount <= MAX

      amount if amount.round(2) == amount
    rescue ArgumentError, TypeError
      nil
    end
  end
end

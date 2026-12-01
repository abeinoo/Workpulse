module Requests
  # Which punches a fingerprint correction changes, and to what — the single
  # implementation of the rules, used at submission (EmployeeRequest), on the
  # review page, in the assessment and at approval (Requests::Approver).
  #
  # Compares the attendance / departure clock times ("HH:MM", blank allowed)
  # with the work date's punches as read on the server when the request was
  # submitted (EmployeeRequest#submitted_*; never client values):
  #
  #   existing punch + same clock time  → unchanged (its exact moment is kept)
  #   existing punch + other time       → changed
  #   missing punch  + time             → added
  #   blank time                        → unchanged (a punch is never removed)
  #
  # A changed check-in is on the work date. A changed check-out follows the
  # overnight rule (OvernightShift) against the final check-in — the new one
  # when it changed, otherwise the existing one, on that punch's own date. An
  # unchanged punch keeps its moment exactly. Pure: no database access.
  class PunchEdit
    FIELDS = %i[check_in check_out].freeze

    # Rule violations, in the order they are reported.
    #   :invalid_time       a time is not a valid clock time
    #   :equal_times        the final attendance and departure clock times are equal
    #   :no_change          nothing differs from the attendance record
    #   :check_in_required  a record to create (none for the date) needs a check-in
    #   :order              the departure would not be after the attendance
    ERRORS = %i[invalid_time equal_times no_change check_in_required order].freeze

    attr_reader :request, :check_in_time, :check_out_time

    def self.for(request, check_in_time: request.requested_check_in_time, check_out_time: request.requested_check_out_time)
      new(request, check_in_time: check_in_time, check_out_time: check_out_time)
    end

    def initialize(request, check_in_time:, check_out_time:)
      @request        = request
      @check_in_time  = check_in_time.to_s.strip.presence
      @check_out_time = check_out_time.to_s.strip.presence
    end

    def original_at(field) = request.public_send(:"submitted_#{field}_at")
    def record_found? = request.submitted_record_found == true

    # field => final moment, for the changed punches only.
    def changes
      @changes ||= FIELDS.select { |field| changed?(field) }.index_with { |field| final_at(field) }
    end

    def changed?(field)
      clock = clock_for(field)
      return false if clock.nil? || invalid_time?

      original = original_at(field)
      original.nil? || clock != local_clock(original)
    end

    # The punch after the correction: the changed moment, else the original one.
    def final_at(field)
      return original_at(field) unless changed?(field)

      field == :check_in ? check_in_at_for(clock_for(:check_in)) : check_out_at_for(clock_for(:check_out))
    end

    # A changed check-out lands on the day after its check-in's date.
    def next_day?(field)
      moment = final_at(field)
      moment.present? && local(moment).to_date > request.requested_for_date
    end

    def error
      return @error if defined?(@error)

      @error = if invalid_time? then :invalid_time
      elsif equal_times? then :equal_times
      elsif changes.empty? then :no_change
      elsif !record_found? && final_at(:check_in).nil? then :check_in_required
      elsif order_invalid? then :order
      end
    end

    def valid? = error.nil?

    # Creates the work date's attendance record on approval (none when submitted).
    def creates_record? = !record_found?

    private

    def clock_for(field) = field == :check_in ? check_in_time : check_out_time

    def invalid_time?
      [ check_in_time, check_out_time ].compact.any? { |time| OvernightShift.minutes(time).nil? }
    end

    def equal_times?
      return false unless changes.any?

      check_in  = final_at(:check_in)
      check_out = final_at(:check_out)
      check_in && check_out && local_clock(check_in) == local_clock(check_out)
    end

    def order_invalid?
      check_in  = final_at(:check_in)
      check_out = final_at(:check_out)
      check_in && check_out && check_out <= check_in
    end

    def check_in_at_for(clock)
      at(request.requested_for_date, clock)
    end

    # Anchored on the final check-in's own date and clock (the overnight rule);
    # without a check-in, on the work date.
    def check_out_at_for(clock)
      anchor = changed?(:check_in) ? check_in_at_for(clock_for(:check_in)) : original_at(:check_in)
      return at(request.requested_for_date, clock) unless anchor

      anchor_local = local(anchor)
      at(OvernightShift.departure_date(anchor_local.to_date, anchor_local.strftime("%H:%M"), clock), clock)
    end

    def at(date, clock)
      minutes = OvernightShift.minutes(clock)
      timezone.local(date.year, date.month, date.day, minutes / 60, minutes % 60)
    end

    def local(moment) = moment.in_time_zone(timezone)
    def local_clock(moment) = local(moment).strftime("%H:%M")
    def timezone = request.user.business.timezone_object
  end
end

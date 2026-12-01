# The single overnight-shift rule for local "HH:MM" clock times entered against
# a work date (shared kernel): attendance always falls on the work date; a
# departure clock time at or before the attendance clock time belongs to the
# following calendar day (e.g. work date Dec 1, 19:00 → 03:00 departs Dec 2).
#
# Used by Attendance::ManualEntryService (manual attendance entry) and
# EmployeeRequest (fingerprint correction requests), so both derive the
# departure date the same way. Pure: no database access, no time zone.
module OvernightShift
  CLOCK = /\A\s*(\d{1,2}):(\d{2})/

  module_function

  # "HH:MM" / "HH:MM:SS" → minutes after midnight; nil when blank or unparseable.
  def minutes(time_str)
    match = time_str.to_s.match(CLOCK) or return nil
    hours, mins = match[1].to_i, match[2].to_i
    return nil if hours > 23 || mins > 59

    hours * 60 + mins
  end

  # The departure falls on the next calendar day.
  def overnight?(attendance_time, departure_time)
    attendance = minutes(attendance_time)
    departure  = minutes(departure_time)
    return false unless attendance && departure

    departure <= attendance
  end

  # The calendar date of the departure punch for a shift on work_date.
  def departure_date(work_date, attendance_time, departure_time)
    overnight?(attendance_time, departure_time) ? work_date + 1 : work_date
  end
end

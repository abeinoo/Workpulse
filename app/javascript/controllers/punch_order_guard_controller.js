import { Controller } from "@hotwired/stimulus"

// Live feedback for check-out punch corrections: the selected check-out must
// be strictly after the check-in. Server-side validation (EmployeeRequest,
// Requests::Approver, Requests::PunchCorrectionApplier) is authoritative —
// this only surfaces the message early and blocks an obviously invalid submit.
// The submit button is never disabled: pickers don't always emit DOM events on
// programmatic changes, so the check is re-run on submit instead.
//
// All values are business-timezone local datetimes "YYYY-MM-DDTHH:MM", so a
// plain string comparison compares the FULL datetime (an overnight check-out
// on the next day is later than the check-in).
//
// Values:
//   checkIn   fixed check-in (reviewer form)
//   checkIns  { "YYYY-MM-DD" work date → check-in } (request form)
// Targets (all optional except error):
//   datetime        one "Y-m-d\TH:i" input (reviewer form)
//   date + time     separate punch date / "H:i" inputs
//   workDate        work-date input, looked up in checkIns
//   attendanceTime  the request form's requested attendance "H:i": the check-in
//                   compared with (left blank: the recorded one); with no date
//                   target, a departure at or before that check-in's clock falls
//                   on the day after its date (OvernightShift — the server's
//                   rule, Requests::PunchEdit)
//   correctionType  correction-type select; guard applies to check-out types only
//   requestType     request-type select; guard applies to punch corrections only
export default class extends Controller {
  static targets = [ "datetime", "date", "time", "workDate", "attendanceTime", "correctionType", "requestType", "error" ]
  static values  = { checkIn: String, checkIns: Object }

  static CHECK_OUT_TYPES = [ "missing_check_out", "wrong_check_out_time" ]

  connect() {
    this.check()
  }

  check() {
    this.errorTarget.hidden = !this.#invalid()
  }

  validate(event) {
    this.check()
    if (this.errorTarget.hidden) return

    event.preventDefault()
    event.stopImmediatePropagation()
    this.errorTarget.scrollIntoView({ block: "center" })
  }

  #invalid() {
    if (this.hasRequestTypeTarget && this.requestTypeTarget.value !== "punch_correction") return false
    if (this.hasCorrectionTypeTarget &&
        !this.constructor.CHECK_OUT_TYPES.includes(this.correctionTypeTarget.value)) return false

    const checkIn  = this.#checkIn()
    const checkOut = this.#checkOut()
    if (!checkIn || !checkOut) return false

    return checkOut <= checkIn
  }

  // The request form's attendance time (the final check-in, on the work date)
  // when entered; otherwise the work date's recorded check-in.
  #checkIn() {
    if (this.checkInValue) return this.checkInValue
    if (!this.hasWorkDateTarget) return
    const attendance = this.#attendanceClock()
    if (attendance && /^\d{4}-\d{2}-\d{2}$/.test(this.workDateTarget.value)) return `${this.workDateTarget.value}T${attendance}`
    return this.checkInsValue[this.workDateTarget.value]
  }

  #checkOut() {
    if (this.hasDatetimeTarget) {
      const value = this.datetimeTarget.value.trim().replace(" ", "T")
      return /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}/.test(value) ? value.slice(0, 16) : null
    }
    if (!this.hasTimeTarget) return null

    const time = this.#clock(this.timeTarget.value)
    let date = this.hasDateTarget ? this.dateTarget.value : ""
    if (!date && this.hasWorkDateTarget) {
      // The overnight rule anchors on the final check-in, on its own date: the
      // requested attendance (on the work date) or, left blank, the recorded
      // check-in — as the server does (Requests::PunchEdit).
      const anchor = this.#checkIn()
      date = anchor ? anchor.slice(0, 10) : this.workDateTarget.value
      if (anchor && time && time <= anchor.slice(11, 16)) date = this.#nextDay(date)
    }
    if (!/^\d{4}-\d{2}-\d{2}$/.test(date || "") || !time) return null

    return `${date}T${time}`
  }

  // "H:i" / "HH:MM[:SS]" → "HH:MM" (string-comparable), or null.
  #clock(value) {
    const match = (value || "").match(/^(\d{1,2}):(\d{2})/)
    return match ? `${match[1].padStart(2, "0")}:${match[2]}` : null
  }

  #attendanceClock() {
    return this.hasAttendanceTimeTarget ? this.#clock(this.attendanceTimeTarget.value) : null
  }

  // "YYYY-MM-DD" + 1 calendar day (UTC arithmetic: no time-zone shift).
  #nextDay(date) {
    if (!/^\d{4}-\d{2}-\d{2}$/.test(date)) return date
    const [ y, m, d ] = date.split("-").map(Number)
    return new Date(Date.UTC(y, m - 1, d + 1)).toISOString().slice(0, 10)
  }
}

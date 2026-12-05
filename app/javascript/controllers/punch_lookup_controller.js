import { Controller } from "@hotwired/stimulus"

// Fingerprint correction form: when the work date changes, load the
// employee's attendance for that date from the server and show it, read-only,
// in "the attendance as recorded" section ("غير موجود" for a missing punch, a
// warning when there is no record). The requested-time fields stay empty: the
// employee enters only the punch(es) to correct, and the server compares them
// with the record it reads itself — nothing shown here is submitted.
//
// Entered corrections are never discarded silently: changing the date while a
// requested time is filled asks first; cancelling restores the previous date
// and keeps every entered value; confirming clears the requested times and
// loads the new date. A response for a date no longer selected is ignored.
//
// Values:  url (the attendance_for_date endpoint), forUserId (on behalf),
//          discardMessage (the confirmation text)
// Targets: requestType, workDate, checkIn, checkOut (the requested times),
//          originalDate, originalCheckIn, originalCheckOut,
//          originalCheckInMissing, originalCheckOutMissing,
//          loading, noRecord, failed
// A date whose only record is soft-deleted (history) reads as no record: the
// approval creates a new active one.
export default class extends Controller {
  static targets = [
    "requestType", "workDate", "checkIn", "checkOut",
    "originalDate", "originalCheckIn", "originalCheckOut", "originalCheckInMissing", "originalCheckOutMissing",
    "loading", "noRecord", "failed"
  ]
  static values = { url: String, forUserId: String, discardMessage: String }

  connect() {
    this.previousDate = this.workDateTarget.value
    this.requestId    = 0
    // Shows the recorded attendance only — a re-rendered form keeps the
    // requested times it was submitted with.
    if (this.#active()) this.load()
  }

  // request type changed
  typeChanged() {
    if (this.#active() && this.loadedDate !== this.workDateTarget.value) this.load()
  }

  // work date changed
  dateChanged() {
    const date = this.workDateTarget.value
    if (date === this.previousDate) return
    if (!this.#active()) { this.previousDate = date; return }

    if (this.#entered() && !window.confirm(this.discardMessageValue)) {
      this.#setValue(this.workDateTarget, this.previousDate)
      return
    }
    this.previousDate = date
    this.#setValue(this.checkInTarget, "")
    this.#setValue(this.checkOutTarget, "")
    this.load()
  }

  async load() {
    const date      = this.workDateTarget.value
    const requestId = ++this.requestId
    this.#showOriginal(null)
    if (!/^\d{4}-\d{2}-\d{2}$/.test(date)) return

    this.loadingTarget.hidden = false
    try {
      const url = new URL(this.urlValue, window.location.origin)
      url.searchParams.set("work_date", date)
      if (this.forUserIdValue) url.searchParams.set("for_user_id", this.forUserIdValue)
      const response = await fetch(url, { headers: { Accept: "application/json" }, credentials: "same-origin" })
      if (!response.ok) throw new Error(`HTTP ${response.status}`)
      const day = await response.json()
      if (!this.#current(requestId, date)) return // a newer date was selected meanwhile

      this.#showOriginal(day)
    } catch (_error) {
      if (this.#current(requestId, date)) this.failedTarget.hidden = false
    } finally {
      if (this.#current(requestId, date)) this.loadingTarget.hidden = true
    }
  }

  // The recorded attendance of the loaded date (null: nothing loaded yet).
  #showOriginal(day) {
    this.loadedDate = day ? day.work_date : null
    this.originalDateTarget.textContent = day ? this.#formatDate(day.work_date) : "—"
    const found = !!day && day.found
    this.#showPunch(this.originalCheckInTarget, this.originalCheckInMissingTarget, day, found ? day.check_in : null)
    this.#showPunch(this.originalCheckOutTarget, this.originalCheckOutMissingTarget, day, found ? day.check_out : null)
    this.noRecordTarget.hidden = !day || day.found
    this.failedTarget.hidden   = true
  }

  #showPunch(valueTarget, missingTarget, day, clock) {
    valueTarget.textContent = clock ? this.#formatClock(clock) : (day ? "" : "—")
    valueTarget.hidden      = !!day && !clock
    missingTarget.hidden    = !day || !!clock
  }

  #current(requestId, date) {
    return requestId === this.requestId && this.workDateTarget.value === date
  }

  #active() {
    return !this.hasRequestTypeTarget || this.requestTypeTarget.value === "punch_correction"
  }

  // A requested time is filled (a correction the employee entered).
  #entered() {
    return this.checkInTarget.value.trim() !== "" || this.checkOutTarget.value.trim() !== ""
  }

  // "HH:MM" → "hh:mm AM/PM" (Latin digits, as the rest of the app shows clocks).
  #formatClock(clock) {
    const [ hours, minutes ] = clock.split(":").map(Number)
    const suffix = hours < 12 ? "AM" : "PM"
    const h12 = hours % 12 === 0 ? 12 : hours % 12
    return `${String(h12).padStart(2, "0")}:${String(minutes).padStart(2, "0")} ${suffix}`
  }

  // "YYYY-MM-DD" → the page's locale long date (e.g. "1 ديسمبر 2026").
  #formatDate(iso) {
    const [ y, m, d ] = iso.split("-").map(Number)
    const lang = document.documentElement.lang || "en"
    return new Intl.DateTimeFormat(lang, { year: "numeric", month: "long", day: "numeric", numberingSystem: "latn",
                                           timeZone: "UTC" }).format(new Date(Date.UTC(y, m - 1, d)))
  }

  // Through the picker when one is attached (keeps its display in sync).
  #setValue(input, value) {
    if (input._flatpickr) input._flatpickr.setDate(value || null, false)
    else input.value = value
    input.dispatchEvent(new Event("change", { bubbles: true }))
  }
}

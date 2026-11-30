import { Controller } from "@hotwired/stimulus"

// The stock-count worksheet: type a product's counted quantity and it is saved
// on its own (POST …/stock_counts/:id/submissions). The server records the
// count time and the ledger baseline at that moment — nothing here is trusted
// for either.
//
// Saving
//  • a row is saved when its quantity is committed: Enter, leaving the field
//    (change — also what a scan or a click elsewhere does), "Confirm count",
//    or before the page is left / the count is submitted. Not while typing,
//    so a half-typed "1" of "12" is never stored as a count.
//  • one request per row at a time; a newer value waits for the one in flight
//    and is sent after it (with the revision it returned), so requests can
//    never arrive out of order. The server also refuses a stale revision.
//  • each attempt carries a client_request_id; retrying the same value reuses
//    it, so a retried / duplicated request is stored once (the server replays).
//  • states: unsaved (typed, not committed) → saving → saved | failed (with the
//    server's message and a Retry button). Failed is never shown as saved.
//  • the field always shows only the latest saved quantity. Editing it and
//    committing saves a new submission that replaces it (the server keeps the
//    earlier ones for audit; the worksheet never shows them). Committing the
//    same value again sends nothing.
// Plus: progress, filters, search, scan → type → Enter → scan loop, and no
// accidental wheel / Arrow-key stepping of quantities.
export default class extends Controller {
  static targets = ["progressBar", "counted", "remaining", "total", "percent", "unsaved",
                    "filterButton", "search", "blockedNotice"]
  static values = { url: String, messages: Object }

  connect() {
    this.filterMode = "all"
    this.query = ""
    this.rowStates = new WeakMap()
    this.#rows().forEach((row) => this.#applyDifference(row))
    this.#refreshProgress()

    this.blockWheel = this.#blockWheel.bind(this)
    this.blockArrows = this.#blockArrows.bind(this)
    this.trackScan = this.#trackScan.bind(this)
    this.beforeUnload = this.#beforeUnload.bind(this)
    this.beforeVisit = this.#beforeVisit.bind(this)
    this.onVisibility = () => { if (document.visibilityState === "hidden") this.#commitAll() }
    this.element.addEventListener("wheel", this.blockWheel, { passive: false })
    this.element.addEventListener("keydown", this.blockArrows)
    this.element.addEventListener("focusin", this.trackScan)
    window.addEventListener("beforeunload", this.beforeUnload)
    document.addEventListener("turbo:before-visit", this.beforeVisit)
    document.addEventListener("visibilitychange", this.onVisibility)
  }

  disconnect() {
    this.element.removeEventListener("wheel", this.blockWheel)
    this.element.removeEventListener("keydown", this.blockArrows)
    this.element.removeEventListener("focusin", this.trackScan)
    window.removeEventListener("beforeunload", this.beforeUnload)
    document.removeEventListener("turbo:before-visit", this.beforeVisit)
    document.removeEventListener("visibilitychange", this.onVisibility)
  }

  // ── Actions ─────────────────────────────────────────────────────────────

  // Typing: the row is unsaved until committed; preview its difference.
  edited(event) {
    const row = this.#rowOf(event.target)
    if (!row) return
    const state = this.#state(row)
    this.#markEntered(row)
    if (!state.inflight) {
      const value = this.#value(row)
      const unchanged = value === (row.dataset.savedQuantity || "")
      this.#setStatus(row, unchanged ? "saved" : (value === "" ? "idle" : "unsaved"))
    }
    this.#applyDifference(row)
    this.#applyFilter(row)
    this.#refreshProgress()
  }

  commit(event) {
    const row = this.#rowOf(event.target)
    if (row) this.#commitRow(row)
  }

  // Enter: save now and move on — back to the scanner after a scan, else to the
  // next uncounted product.
  commitAndNext(event) {
    event.preventDefault()
    const row = this.#rowOf(event.target)
    if (!row) return
    this.#commitRow(row)
    this.#moveOn(row)
  }

  retry(event) {
    const row = this.#rowOf(event.target)
    if (row) this.#commitRow(row, { force: true })
  }

  // "Confirm count" on an unverified / system row: the shown quantity was
  // physically counted — saved exactly as if it had been typed.
  confirmRow(event) {
    const row = this.#rowOf(event.target)
    const input = row?.querySelector("[data-quantity-field]")
    if (!input) return
    if (input.value.trim() === "") { input.focus(); return }
    this.#markEntered(row)
    this.#commitRow(row, { force: true })
  }

  // "Submit for approval": wait for every save, then submit the sheet (the
  // server re-checks every row) — refused while any quantity is unsaved.
  // Started on a mouse pointerdown as well as on click: pressing the button
  // leaves the quantity field, whose save may change the row's height before
  // the mouse is released, and the click would then miss the button. One run
  // at a time; the click that follows the pointerdown joins it.
  complete(event) {
    if (event.type === "pointerdown" && event.pointerType !== "mouse") return
    if (event.type === "click") event.preventDefault()
    if (this.completeRun) return
    const button = event.currentTarget
    this.completeRun = this.#runComplete(button).finally(() => { this.completeRun = null })
  }

  async #runComplete(button) {
    await this.flush()
    const unsaved = this.#rows().filter((row) => this.#isUnsaved(row))
    if (unsaved.length > 0) {
      this.#showBlocked(this.messagesValue.complete_blocked.replace("__COUNT__", unsaved.length))
      this.#setFilter("unsaved")
      return
    }
    if (this.hasBlockedNoticeTarget) this.blockedNoticeTarget.hidden = true
    const pending = this.#rows().filter((row) => row.dataset.unverified === "true").length
    button.dataset.turboConfirm = pending > 0
      ? button.dataset.confirmSome.replace("__COUNT__", pending)
      : button.dataset.confirmNone
    this.leaving = true
    this.element.requestSubmit(button)       // not a click: never re-enters #complete
    setTimeout(() => { this.leaving = false }, 0)
  }

  filter(event) {
    this.#setFilter(event.currentTarget.dataset.filter || "all")
  }

  search() {
    this.query = (this.searchTarget.value || "").trim().toLowerCase()
    this.#rows().forEach((row) => this.#applyFilter(row))
  }

  // Enter in the search box → the first matching product's quantity.
  searchEnter(event) {
    event.preventDefault()
    const row = this.#rows().find((r) => !r.hidden)
    const input = row?.querySelector("[data-quantity-field]")
    input?.focus()
    input?.select?.()
  }

  // Commits every unsaved row and resolves when no save is in flight.
  async flush() {
    this.#commitAll()
    const inflight = this.#rows().map((row) => this.#state(row).promise).filter(Boolean)
    await Promise.allSettled(inflight)
    // A value queued behind a finished request is in flight now.
    if (this.#rows().some((row) => this.#state(row).inflight)) await this.flush()
  }

  // ── Saving ──────────────────────────────────────────────────────────────

  // Saves every unsaved row and retries every failed one (a retry reuses its
  // request id, so a save the server already stored is not stored twice).
  #commitAll() {
    this.#rows().forEach((row) => {
      const state = this.#state(row)
      if (state.status === "unsaved") this.#commitRow(row)
      else if (state.status === "failed" && state.lastFailed) this.#commitRow(row, { force: true })
    })
  }

  #commitRow(row, { force = false } = {}) {
    const state = this.#state(row)
    const value = this.#value(row)

    if (value === "") {                                // a count is never cleared
      if (row.dataset.fixed === "true" && !state.inflight) {
        row.querySelector("[data-quantity-field]").value = row.dataset.savedQuantity || ""
        this.#applyDifference(row)
      }
      if (!state.inflight && state.status !== "failed") this.#setStatus(row, row.dataset.fixed === "true" ? "saved" : "idle")
      return
    }
    const saved = row.dataset.savedQuantity || ""
    if (row.dataset.fixed === "true" && value === saved) {   // unchanged: nothing to send
      if (!state.inflight) this.#setStatus(row, "saved")
      return
    }
    const entered = row.querySelector("[data-entered-flag]")?.value === "1"
    if (!force && !entered && value === saved) return
    if (state.inflight) {
      if (state.inflight.value !== value) state.queued = true
      return
    }
    this.#send(row, { value })
  }

  #send(row, attempt) {
    const state = this.#state(row)
    const last = state.lastFailed
    attempt.requestId = (last && last.value === attempt.value)
      ? last.requestId
      : this.#uuid()
    state.inflight = attempt
    // Read-only while saving: nothing typed meanwhile can be overwritten by the reply.
    row.querySelector("[data-quantity-field]").readOnly = true
    this.#setStatus(row, "saving")

    state.promise = this.#post(row, attempt)
      .then(({ response, data }) => this.#handleResponse(row, attempt, response, data))
      .catch(() => {
        state.lastFailed = attempt
        this.#setStatus(row, "failed", this.messagesValue.offline)
      })
      .finally(() => {
        state.inflight = null
        state.promise = null
        row.querySelector("[data-quantity-field]").readOnly = false
        this.#applyDifference(row)
        this.#applyFilter(row)
        this.#refreshProgress()
        if (state.queued) {
          state.queued = false
          this.#commitRow(row)
        }
      })
    return state.promise
  }

  async #post(row, attempt) {
    const response = await fetch(this.urlValue, {
      method: "POST",
      credentials: "same-origin",
      keepalive: true,
      headers: {
        "Accept": "application/json",
        "Content-Type": "application/json",
        "X-CSRF-Token": document.querySelector('meta[name="csrf-token"]')?.content || ""
      },
      body: JSON.stringify({
        item_id: row.dataset.itemId || null,
        product_id: row.dataset.productId,
        counted_quantity: attempt.value,
        client_request_id: attempt.requestId,
        expected_revision: row.dataset.revision || "0"
      })
    })
    // Anything but our JSON (a redirect to a sign-in page, an error page) is a failure.
    const json = (response.headers.get("Content-Type") || "").includes("application/json")
    const data = json ? await response.json() : null
    if (!data || response.redirected) throw new Error("unexpected response")
    return { response, data }
  }

  #handleResponse(row, attempt, response, data) {
    const state = this.#state(row)
    if (response.ok && data.ok && data.item) {
      state.lastFailed = null
      this.#applySaved(row, data.item)
      return
    }
    if (response.status === 409 && data.item) {
      // The row changed meanwhile (counted by someone else, or a newer
      // revision): show the stored count; the entry is NOT saved and the row
      // says so ("conflict") until it is edited and saved again. It does not
      // block completion — the row holds a valid stored count.
      state.lastFailed = null
      this.#applySaved(row, data.item)
      const lost = this.messagesValue.conflict_entry.replace("__VALUE__", attempt.value)
      this.#setStatus(row, "conflict", `${data.error} ${lost}`)
      return
    }
    state.lastFailed = attempt
    this.#setStatus(row, "failed", data.error || this.messagesValue.failed)
  }

  // The server's stored count becomes the row's state.
  #applySaved(row, item) {
    const input = row.querySelector("[data-quantity-field]")
    row.dataset.itemId = item.id
    row.dataset.revision = String(item.revision)
    row.dataset.counted = String(!!item.counted)
    row.dataset.fixed = String(!!item.physical)
    row.dataset.savedQuantity = item.physical ? (item.counted_quantity || "") : ""
    row.dataset.systemQuantity = item.system_quantity || "0"
    row.dataset.differenceSign = item.difference_sign == null ? "" : String(item.difference_sign)
    if (item.physical) {
      row.dataset.unverified = "false"
      row.querySelector("[data-confirm-row]")?.setAttribute("hidden", "")
      row.querySelector("[data-unverified-hint]")?.setAttribute("hidden", "")
      input.value = item.counted_quantity          // only the latest saved quantity
    }
    const display = row.querySelector("[data-system-display]")
    if (display) display.textContent = item.system_quantity
    const original = row.querySelector("[data-original-quantity]")
    if (original) original.value = item.counted_quantity || ""
    const entered = row.querySelector("[data-entered-flag]")
    if (entered) entered.value = "0"
    this.#setStatus(row, "saved", item.counted_by
      ? this.messagesValue.saved_by.replace("__BY__", item.counted_by).replace("__AT__", item.counted_at || "")
      : this.messagesValue.saved)
  }

  // ── Row state ───────────────────────────────────────────────────────────

  #state(row) {
    let state = this.rowStates.get(row)
    if (!state) {
      const fixed = row.dataset.fixed === "true"
      state = { status: fixed ? "saved" : "idle", inflight: null, queued: false, promise: null,
                lastFailed: null }
      this.rowStates.set(row, state)
    }
    return state
  }

  #setStatus(row, status, text) {
    const state = this.#state(row)
    state.status = status
    row.dataset.saveState = status
    const badge = row.querySelector("[data-save-status]")
    const error = row.querySelector("[data-save-error]")
    const retry = row.querySelector("[data-retry]")
    const labels = { saving: this.messagesValue.saving, saved: this.messagesValue.saved,
                     unsaved: this.messagesValue.unsaved, failed: this.messagesValue.failed,
                     conflict: this.messagesValue.failed }
    const classes = { saving: "badge-neutral", saved: "badge-success", unsaved: "badge-warning",
                      failed: "badge-danger", conflict: "badge-danger" }
    if (badge) {
      badge.classList.remove("badge-neutral", "badge-success", "badge-warning", "badge-danger")
      if (status === "idle") {
        badge.hidden = true
      } else {
        badge.hidden = false
        badge.classList.add(classes[status])
        badge.textContent = status === "saved" && text ? text : labels[status]
      }
    }
    if (error) {
      const message = [ "failed", "unsaved", "conflict" ].includes(status) ? (text || "") : ""
      error.textContent = message
      error.hidden = message === "" || (status === "saved")
    }
    if (retry) retry.hidden = !(status === "failed" && state.lastFailed)
    this.#refreshProgress()
  }

  #isUnsaved(row) {
    const status = this.#state(row).status
    return status === "unsaved" || status === "failed" || status === "saving"
  }

  #markEntered(row) {
    const flag = row.querySelector("[data-entered-flag]")
    if (flag) flag.value = "1"
  }

  #value(row) { return (row.querySelector("[data-quantity-field]")?.value || "").trim() }
  #rowOf(element) { return element?.closest?.("[data-line-row]") }
  #rows() { return Array.from(this.element.querySelectorAll("[data-line-row]")) }

  #uuid() {
    if (window.crypto?.randomUUID) return window.crypto.randomUUID()
    return `${Date.now().toString(36)}-${Math.random().toString(36).slice(2)}-${Math.random().toString(36).slice(2)}`
  }

  // ── Navigation ──────────────────────────────────────────────────────────

  #moveOn(row) {
    if (row.dataset.viaScan === "true") {
      delete row.dataset.viaScan
      const scanner = this.element.querySelector('[data-barcode-scanner-target="input"]')
      if (scanner) { scanner.focus(); scanner.select?.(); return }
    }
    const rows = this.#rows()
    const next = rows.slice(rows.indexOf(row) + 1).find((r) => !r.hidden && r.dataset.fixed !== "true")
    const input = next?.querySelector("[data-quantity-field]")
    if (input) { input.focus(); input.select?.() } else row.querySelector("[data-quantity-field]")?.blur()
  }

  // A quantity field focused from the barcode field was reached by a scan.
  #trackScan(event) {
    if (!event.target.matches?.("[data-quantity-field]")) return
    const from = event.relatedTarget
    const row = this.#rowOf(event.target)
    if (row && from?.matches?.('[data-barcode-scanner-target="input"]')) row.dataset.viaScan = "true"
  }

  #beforeUnload(event) {
    if (this.leaving) return
    this.#commitAll()
    if (this.#rows().some((row) => this.#isUnsaved(row))) {
      event.preventDefault()
      event.returnValue = ""
    }
  }

  // Leaving within the app: finish saving first; ask only if something is
  // still not saved.
  #beforeVisit(event) {
    if (this.leaving) return
    if (!this.#rows().some((row) => this.#isUnsaved(row))) return
    event.preventDefault()
    const url = event.detail.url
    this.flush().then(() => {
      const unsaved = this.#rows().some((row) => this.#isUnsaved(row))
      if (unsaved && !window.confirm(this.messagesValue.leave_unsaved)) return
      this.leaving = true
      if (window.Turbo?.visit) window.Turbo.visit(url)
      else window.location.href = url
    })
  }

  #showBlocked(message) {
    if (!this.hasBlockedNoticeTarget) return
    this.blockedNoticeTarget.textContent = message
    this.blockedNoticeTarget.hidden = false
  }

  // ── Display ─────────────────────────────────────────────────────────────

  // Scrolling over a focused quantity field scrolls the page instead of
  // stepping the value.
  #blockWheel(event) {
    const field = event.target.closest?.("[data-quantity-field]")
    if (!field || document.activeElement !== field) return
    event.preventDefault()
    window.scrollBy(event.deltaX, event.deltaY)
  }

  // Arrow Up / Down never step a quantity.
  #blockArrows(event) {
    if (event.key !== "ArrowUp" && event.key !== "ArrowDown") return
    if (event.target.closest?.("[data-quantity-field]")) event.preventDefault()
  }

  #setFilter(mode) {
    this.filterMode = mode
    this.filterButtonTargets.forEach((btn) => btn.classList.toggle("is-active", btn.dataset.filter === this.filterMode))
    this.#rows().forEach((row) => this.#applyFilter(row))
  }

  // Saved state for progress / filters; a typed, unsaved value only previews
  // its difference.
  #figures(row) {
    const counted = row.dataset.counted === "true"
    const value = this.#value(row)
    const system = parseFloat(row.dataset.systemQuantity) || 0
    const typed = value !== "" && value !== (row.dataset.savedQuantity || "") && this.#state(row).status !== "saved"
    if (typed) return { counted, shown: true, diff: (parseFloat(value) || 0) - system }
    if (value === "") return { counted, shown: false, diff: null }
    return { counted, shown: true, diff: (parseFloat(value) || 0) - system }
  }

  #applyDifference(row) {
    const badge = row?.querySelector("[data-difference]")
    if (!badge) return
    const { shown, diff } = this.#figures(row)
    badge.classList.remove("badge-success", "badge-warning", "badge-danger", "badge-neutral")
    if (!shown) {
      badge.textContent = "—"
      badge.classList.add("badge-neutral")
      return
    }
    badge.textContent = (diff > 0 ? "+" : "") + this.#format(diff)
    badge.classList.add(diff === 0 ? "badge-success" : diff > 0 ? "badge-warning" : "badge-danger")
  }

  #applyFilter(row) {
    if (!row) return
    const { counted, diff } = this.#figures(row)
    const matches = this.query === "" || (row.dataset.search || "").includes(this.query)
    const visible = matches && (
      this.filterMode === "counted"     ? counted :
      this.filterMode === "not_counted" ? !counted :
      this.filterMode === "differences" ? (counted && diff !== null && diff !== 0) :
      this.filterMode === "unsaved"     ? (this.#isUnsaved(row) || this.#state(row).status === "conflict") :
      true)
    row.hidden = !visible
  }

  #refreshProgress() {
    const rows = this.#rows()
    const total = rows.length
    const counted = rows.filter((row) => row.dataset.counted === "true").length
    const unsaved = rows.filter((row) => this.#isUnsaved(row)).length
    const pct = total === 0 ? 0 : Math.round((counted * 100) / total)

    if (this.hasCountedTarget)   this.countedTarget.textContent = counted
    if (this.hasRemainingTarget) this.remainingTarget.textContent = total - counted
    if (this.hasTotalTarget)     this.totalTarget.textContent = total
    if (this.hasUnsavedTarget)   this.unsavedTarget.textContent = unsaved
    if (this.hasPercentTarget)   this.percentTarget.textContent = `${pct}%`
    if (this.hasProgressBarTarget) this.progressBarTarget.style.width = `${pct}%`
  }

  #format(n) {
    return Number.isInteger(n) ? String(n) : n.toFixed(3).replace(/\.?0+$/, "")
  }
}

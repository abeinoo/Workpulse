import { Controller } from "@hotwired/stimulus"
import { words, scopeSelect, scopeIds, savedIds, writeScopeIds, scopeAllowed, offeredOptions, isActive,
         isGranted, scopeState, scopeOptional } from "lib/inventory_scope_fields"

// P6.2 (2026-11-28): the ONE warehouse scope picker of Role Edit.
//
// Each warehouse-scoped inventory permission row keeps its form state in its
// own fields, exactly as before: the scope <select> and one hidden
// permission_role[warehouse_scopes][perm][] input per selected warehouse.
// Its chip opens this picker on a PENDING copy of that state; only Apply
// writes it back (then a change event lets permission-role-form mark the
// form dirty and refresh counts, warnings and the notice). Cancel, Escape
// and closing discard it. Opening another permission always starts from
// that permission's own fields, so nothing leaks between targets.
//
// "Select all listed" ticks the warehouses listed now (active, matching the
// search) — an explicit list of ids; there is no all-warehouses rule. An
// inactive warehouse can be kept when the permission already has it, never
// newly added. The server (OrganizationAccess::RoleWarehouseScopes) checks
// everything again on save.
//
// "None" (an empty kind) is offered only on a row whose scope is OPTIONAL
// (data-scope-optional): applying it empties the scope value and the
// warehouse list, so the saved role has no scope for that permission.
export default class extends Controller {
  static targets = ["row", "dialog", "permissionName", "kind", "noneKind", "listPanel", "search", "count",
                    "option", "noMatch", "noOptions"]
  static values  = { labels: Object }

  connect() {
    this.refreshChips()
  }

  // ── Open / close ──────────────────────────────────────────────────────────

  open(event) {
    const row = event.currentTarget.closest("[data-inventory-scope-picker-target~='row']")
    if (!row || !this.hasDialogTarget || !isGranted(this.element, row.dataset.forPerm)) return

    this.activeRow = row
    this.opener    = event.currentTarget
    this.saved     = new Set(savedIds(row))
    this.pending   = { kind: scopeSelect(row).value, ids: new Set(scopeIds(row)) }

    this.permissionNameTarget.textContent = row.dataset.permissionName || row.dataset.forPerm
    if (this.hasNoneKindTarget) {
      const optional = scopeOptional(row)
      this.noneKindTarget.hidden = !optional
      this.noneKindTarget.querySelector("input").disabled = !optional
    }
    this.kindTargets.forEach(radio => { radio.checked = radio.value === this.pending.kind })
    if (this.hasSearchTarget) this.searchTarget.value = ""
    this._renderOptions()
    this._renderKind()

    this.dialogTarget.showModal()
    const focus = this.kindTargets.find(r => r.checked && !r.disabled) || this.kindTargets.find(r => !r.disabled)
    focus?.focus()
  }

  // Cancel button, Escape (the dialog's cancel event): discard pending edits.
  cancel(event) {
    event?.preventDefault()
    this._finish()
  }

  // The dialog closed some other way (e.g. a repeated Escape): discard too.
  // The close event is delivered as a separate task, after the close that
  // queued it: when Apply / Cancel / Escape closed the picker and another chip
  // opened it again before that task ran, the dialog is open once more and the
  // stale event must not close the new target (BUG-078).
  closed() {
    if (this.activeRow && !this.dialogTarget.open) this._finish()
  }

  apply() {
    const row = this.activeRow
    if (!row || !this.pending) return this._finish()

    const select  = scopeSelect(row)
    const kind    = scopeAllowed(row, this.pending.kind) ? this.pending.kind : select.value
    const offered = offeredOptions(this.element, row.dataset.forPerm).map(o => o.dataset.id)
    // None (optional scope): no warehouse list either.
    const ids     = kind === "" && scopeOptional(row) ? [] : offered.filter(id => this.pending.ids.has(id)) // in list order; only this permission's offer
    const changed = kind !== select.value || ids.join(" ") !== scopeIds(row).join(" ")

    if (changed) {
      select.value = kind
      writeScopeIds(row, ids)
    }
    this._finish()
    if (changed) select.dispatchEvent(new Event("change", { bubbles: true }))
    this._renderChip(row)
  }

  // ── Pending edits (never touch the row) ───────────────────────────────────

  chooseKind(event) {
    event.stopPropagation()
    if (!this.pending) return
    this.pending.kind = event.currentTarget.value
    this._renderKind()
  }

  tick(event) {
    event.stopPropagation()
    if (!this.pending) return
    const box = event.currentTarget
    if (box.checked) this.pending.ids.add(box.value)
    else this.pending.ids.delete(box.value)
    this._renderCount()
  }

  filter(event) {
    event?.stopPropagation()
    this._renderOptions()
  }

  selectListed() {
    if (!this.pending) return
    offeredOptions(this.element, this.activeRow.dataset.forPerm)
        .filter(option => !option.hidden && isActive(option))
        .forEach(option => this.pending.ids.add(option.dataset.id))
    this._renderOptions()
  }

  clearSelection() {
    if (!this.pending) return
    this.pending.ids.clear()
    this._renderOptions()
  }

  // ── Chips: always the row's live state ─────────────────────────────────────

  refreshChips() {
    this.rowTargets.forEach(row => this._renderChip(row))
    this.dispatch("refreshed") // the live summary (P6.3) reads the chips' states
  }

  _renderChip(row) {
    const chip  = row.querySelector("[data-role='scope-chip']")
    const label = row.querySelector("[data-role='scope-chip-label']")
    if (!chip || !label) return
    const state = scopeState(this.element, row)
    const count = scopeIds(row).length
    label.textContent = (this.labelsValue[state] || state).replace("__COUNT__", count)
    chip.dataset.state = state
    chip.className = `permission-scope-chip permission-scope-chip--${state}`
    chip.disabled = state === "not_granted"
  }

  // ── Rendering the dialog ──────────────────────────────────────────────────

  _renderKind() {
    if (this.hasListPanelTarget) this.listPanelTarget.hidden = this.pending?.kind !== "selected_warehouses"
  }

  _renderOptions() {
    const perm  = this.activeRow?.dataset.forPerm
    const query = this.hasSearchTarget ? this.searchTarget.value.trim().toLowerCase() : ""
    let offered = 0
    let shown   = 0
    this.optionTargets.forEach(option => {
      const box      = option.querySelector("input[type='checkbox']")
      const isOffer  = Boolean(perm) && words(option.dataset.grantableFor).includes(perm)
      const matches  = !query || (option.dataset.search || "").includes(query)
      const id       = option.dataset.id
      option.hidden  = !(isOffer && matches)
      if (isOffer) offered += 1
      if (isOffer && matches) shown += 1
      box.checked  = Boolean(this.pending?.ids.has(id))
      box.disabled = !(isActive(option) || this.saved?.has(id)) // inactive: keep only, never add
      option.classList.toggle("scope-picker__option--inactive", !isActive(option))
    })
    if (this.hasNoOptionsTarget) this.noOptionsTarget.hidden = offered > 0
    if (this.hasNoMatchTarget) this.noMatchTarget.hidden = offered === 0 || shown > 0
    this._renderCount()
  }

  _renderCount() {
    if (!this.hasCountTarget) return
    this.countTarget.textContent = (this.labelsValue.picker_count || "__COUNT__").replace("__COUNT__", this.pending?.ids.size || 0)
  }

  // ── Helpers ───────────────────────────────────────────────────────────────

  _finish() {
    if (this.hasDialogTarget && this.dialogTarget.open) this.dialogTarget.close()
    const opener = this.opener
    this.activeRow = null
    this.pending   = null
    this.saved     = null
    this.opener    = null
    opener?.focus()
  }
}

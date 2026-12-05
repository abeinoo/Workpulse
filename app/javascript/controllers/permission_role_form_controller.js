import { Controller } from "@hotwired/stimulus"

// Role Edit form.
//
// deps:  { "manage_attendance": ["view_attendance"], ... }
// When checking a permission: auto-check its required dependencies.
// When unchecking a permission: auto-uncheck any permissions that depend on it.
//
// P6.5 (2026-11-29) — safety, all display-only (the server decides on save):
//   * Confirmation before an action ENABLES a broad permission (Manage
//     Inventory) or ten or more permissions at once — a checkbox, a group or
//     section "All", Select all, a preset. ONE dialog per action, listing what
//     it would enable (dependencies included); Cancel leaves the form as it
//     was. Deselecting never asks. Selection logic is otherwise unchanged.
//   * Discard changes: confirm, then reload the role as saved.
//   * A refused save re-renders with the form marked changed, the errors
//     linked to their rows, and the affected sections open.
//   * Events from dialogs and bulk "Include" controls (data-form-ignore) and
//     the search box are never form changes.
// P6.6: a "Sections" button brings the section bar back (sticky positioning
// is inert inside .app-shell).
const CONFIRM_THRESHOLD = 10

export default class extends Controller {
  static targets = ["group", "groupToggle", "checkbox", "scopeRow", "scopeSelect",
                    "searchInput", "groupsContainer", "noResults",
                    "roleTypeSelect", "applyDefaultsBtn", "scopeNotice", "groupCount", "unsaved",
                    "sectionLink", "sectionNav", "backToSections", "discardButton", "errorSummary",
                    "confirmDialog", "confirmTitle", "confirmLead", "confirmBroad", "confirmCount", "confirmList",
                    "confirmButton"]
  static values  = { deps: Object, defaults: Object, countLabel: String, labels: Object, broad: Array,
                     discardUrl: String, initiallyDirty: Boolean }

  connect() {
    this.dirty = false
    this.updateAllGroupToggles()
    this._syncApplyDefaultsBtn()
    if (this.initiallyDirtyValue) this._setDirty(true) // a refused save: the form holds unsaved input
    this._beforeUnload = (event) => { if (this.dirty) { event.preventDefault(); event.returnValue = "" } }
    this._beforeVisit  = (event) => {
      if (this.dirty && !window.confirm(this.unsavedTarget?.dataset.leaveConfirm || "")) event.preventDefault()
    }
    this._onScroll = () => { if (!this._scrollQueued) { this._scrollQueued = true; requestAnimationFrame(() => this._syncJumpButton()) } }
    window.addEventListener("beforeunload", this._beforeUnload)
    document.addEventListener("turbo:before-visit", this._beforeVisit)
    window.addEventListener("scroll", this._onScroll, { passive: true })
    this._focusErrors()
  }

  disconnect() {
    window.removeEventListener("beforeunload", this._beforeUnload)
    document.removeEventListener("turbo:before-visit", this._beforeVisit)
    window.removeEventListener("scroll", this._onScroll)
  }

  // ── Unsaved changes ───────────────────────────────────────────────────────
  // Any edit marks the form dirty: a badge by the Save button, and a warning
  // before leaving the page. Saving clears it. (The search box, dialogs and
  // bulk "Include" controls are not edits.)

  markDirty(event) {
    if (this._ignored(event)) return
    // A checkbox / radio also fires "input" before "change"; only its change
    // counts — that one is held back while a confirmation is pending.
    if (event?.type === "input" && ["checkbox", "radio"].includes(event.target?.type)) return
    this._setDirty(true)
  }

  markSaved() {
    this.dirty = false
  }

  _setDirty(dirty) {
    this.dirty = dirty
    if (this.hasUnsavedTarget) this.unsavedTarget.hidden = !dirty
    if (this.hasDiscardButtonTarget) this.discardButtonTarget.disabled = !dirty
  }

  _ignored(event) {
    if (this.hasSearchInputTarget && event?.target === this.searchInputTarget) return true
    return Boolean(event?.target?.closest?.("[data-form-ignore]"))
  }

  // ── Bulk select ────────────────────────────────────────────────────────────

  selectAll() {
    const apply = () => {
      this.checkboxTargets.forEach(cb => { cb.checked = true })
      this._syncAllScopeRows()
      this._afterProgrammaticChange()
    }
    const enabling = this._enabling(this.checkboxTargets.filter(cb => !cb.checked).map(cb => cb.dataset.perm))
    if (this._needsConfirm(enabling)) this._confirm({ perms: enabling }, apply)
    else apply()
  }

  clearAll() {
    this.checkboxTargets.forEach(cb => { cb.checked = false })
    this._syncAllScopeRows()
    this._afterProgrammaticChange()
  }

  // ── Group toggle ───────────────────────────────────────────────────────────

  toggleGroup(event) {
    const toggle = event.currentTarget
    const group  = toggle.closest("[data-permission-role-form-target~='group']")
    if (toggle.checked) {
      const boxes    = [...group.querySelectorAll("[data-permission-role-form-target~='checkbox']")]
      const enabling = this._enabling(boxes.filter(cb => !cb.checked).map(cb => cb.dataset.perm))
      if (this._needsConfirm(enabling)) {
        event.stopPropagation()   // not applied (yet): no form change
        this._syncGroupToggle(group) // the toggle shows the real state again
        this._confirm({ perms: enabling }, () => {
          this._applyGroup(group, true)
          this._afterProgrammaticChange()
        })
        return
      }
    }
    this._applyGroup(group, toggle.checked)
  }

  _applyGroup(group, checked) {
    group.querySelectorAll("[data-permission-role-form-target~='checkbox']")
         .forEach(cb => {
           if (cb.checked !== checked) {
             cb.checked = checked
             this._enforceDependencies(cb)
             this._syncScopeRow(cb)
           }
         })
  }

  updateGroupToggle(event) {
    const group = event.currentTarget
                       .closest("[data-permission-role-form-target~='group']")
    if (!group) return
    this._syncGroupToggle(group)
  }

  updateAllGroupToggles() {
    this.groupTargets.forEach(g => this._syncGroupToggle(g))
    this._syncSectionLinks()
    this.dispatch("refreshed") // inventory-scope-picker refreshes its chips
  }

  // ── Inventory section navigation (P6.1) ──────────────────────────────────
  // Display only: each link shows its section's selected / total count and
  // warns while a selected warehouse-scoped permission there still lacks a
  // scope the server would accept (none chosen, or Selected warehouses with
  // none ticked). The server refuses those regardless.

  jumpToSection(event) {
    const link  = event.currentTarget
    const group = this.groupTargets.find(g => g.dataset.group === link.dataset.section)
    event.preventDefault()
    if (!group || group.style.display === "none") return // no match while searching
    group.open = true
    group.scrollIntoView({ block: "start" })
    group.querySelector("summary")?.focus({ preventScroll: true })
    // Mark the section's nav link — also when the jump came from the summary (P6.3).
    this.sectionLinkTargets.forEach(l => {
      if (l.dataset.section === link.dataset.section) l.setAttribute("aria-current", "true")
      else l.removeAttribute("aria-current")
    })
  }

  // P6.6: back to the section bar from deep in the inventory sections.
  backToSections(event) {
    event.preventDefault()
    if (!this.hasSectionNavTarget) return
    this.sectionNavTarget.scrollIntoView({ block: "start" })
    const current = this.sectionLinkTargets.find(l => l.hasAttribute("aria-current")) || this.sectionLinkTargets[0]
    ;(current || this.sectionNavTarget).focus({ preventScroll: true })
    this._syncJumpButton()
  }

  _syncJumpButton() {
    this._scrollQueued = false
    if (!this.hasBackToSectionsTarget || !this.hasSectionNavTarget) return
    const nav    = this.sectionNavTarget.getBoundingClientRect()
    const module = this.sectionNavTarget.closest("[data-testid='inventory-module']")?.getBoundingClientRect()
    this.backToSectionsTarget.hidden = !(nav.bottom < 0 && module && module.bottom > window.innerHeight / 3)
  }

  // Any change in the form (a dependency, a group toggle, a scope or a
  // warehouse tick) refreshes the counts, the section warnings and the notice.
  refreshDisplay(event) {
    if (this._ignored(event)) return
    this.updateAllGroupToggles()
    this.syncScopeNotice()
  }

  _afterProgrammaticChange() {
    this.updateAllGroupToggles()
    this.syncScopeNotice()
    this._setDirty(true)
  }

  // ── Role archetype ────────────────────────────────────────────────────────

  onRoleTypeChange() {
    this._syncApplyDefaultsBtn()
  }

  // A preset replaces the selection: always confirmed (as before), in the same
  // dialog that lists what it enables (and explains a broad permission).
  applyDefaults(event) {
    const btn      = event.currentTarget
    const roleType = this.roleTypeSelectTarget.value
    const defaults = this.defaultsValue[roleType] || []
    const apply = () => {
      this.checkboxTargets.forEach(cb => { cb.checked = defaults.includes(cb.dataset.perm) })
      this._syncAllScopeRows()
      this._afterProgrammaticChange()
    }
    const enabling = defaults.filter(perm => this._checkboxFor(perm) && !this._checkboxFor(perm).checked)
    this._confirm({ title: btn.textContent.trim(), lead: btn.dataset.confirm, perms: enabling, accept: btn.textContent.trim() }, apply)
  }

  // A preset (or any change) can tick inventory permissions whose warehouse
  // scope is still unchosen: flag each such row and show one notice, so the
  // required choice is visible before saving (I6). Display only — the server
  // refuses a missing scope regardless.
  syncScopeNotice() {
    if (!this.hasScopeNoticeTarget) return
    let missing = 0
    this.scopeRowTargets.forEach(row => {
      if (!row.classList.contains("permission-scope-row--warehouse")) return
      const select = row.querySelector("select")
      const empty  = this._checkboxFor(row.dataset.forPerm)?.checked && select && !select.value &&
                     row.dataset.scopeOptional !== "true" // an optional scope may stay unset
      row.classList.toggle("permission-scope-row--required", Boolean(empty))
      if (empty) missing += 1
    })
    this.scopeNoticeTarget.hidden = missing === 0
  }

  _syncApplyDefaultsBtn() {
    if (!this.hasApplyDefaultsBtnTarget || !this.hasRoleTypeSelectTarget) return
    const roleType = this.roleTypeSelectTarget.value
    this.applyDefaultsBtnTarget.style.display = roleType ? "" : "none"
  }

  // ── Per-permission change: enforce dependency rules ────────────────────────

  onPermissionChange(event) {
    const cb = event.currentTarget
    if (cb.checked) {
      cb.checked = false // measured as not yet enabled
      const enabling = this._enabling([cb.dataset.perm])
      cb.checked = true
      if (this._needsConfirm(enabling)) {
        cb.checked = false       // not applied until confirmed
        event.stopPropagation()  // no form change yet
        this._confirm({ perms: enabling }, () => {
          cb.checked = true
          this._applyPermissionChange(cb)
          this._setDirty(true)
        })
        return
      }
    }
    this._applyPermissionChange(cb)
  }

  _applyPermissionChange(cb) {
    this._enforceDependencies(cb)
    this._syncScopeRow(cb)
    this.updateAllGroupToggles()
    this.syncScopeNotice()
  }

  // ── Confirmation dialog (P6.5) ────────────────────────────────────────────

  // The permissions an action would newly enable: the given ones (if not
  // already enabled) and, recursively, their requirements not yet enabled.
  _enabling(perms) {
    const result = []
    const visit = (perm) => {
      const box = this._checkboxFor(perm)
      if (!box || box.checked || result.includes(perm)) return
      result.push(perm)
      ;(this.depsValue[perm] || []).forEach(visit)
    }
    perms.forEach(visit)
    return result
  }

  _needsConfirm(perms) {
    return perms.length >= CONFIRM_THRESHOLD || perms.some(perm => this.broadValue.includes(perm))
  }

  _confirm({ title, lead, perms = [], accept }, onAccept) {
    if (!this.hasConfirmDialogTarget) return onAccept()
    const broad = perms.some(perm => this.broadValue.includes(perm))
    this._onConfirm = onAccept
    this._confirmOpener = document.activeElement
    this.confirmTitleTarget.textContent = title || (broad ? this._t("broad_title") : this._t("enable_title"))
    this.confirmLeadTarget.textContent = lead || ""
    this.confirmLeadTarget.hidden = !lead
    this.confirmBroadTarget.hidden = !broad
    this.confirmCountTarget.textContent = this._t("enable_count", { count: perms.length })
    this.confirmCountTarget.hidden = perms.length === 0
    const ordered = [...perms.filter(p => this.broadValue.includes(p)), ...perms.filter(p => !this.broadValue.includes(p))]
    this.confirmListTarget.replaceChildren(...ordered.map(perm => {
      const li = document.createElement("li")
      li.textContent = this._checkboxFor(perm)?.dataset.label || perm
      li.dataset.perm = perm
      return li
    }))
    this.confirmListTarget.hidden = perms.length === 0
    this.confirmButtonTarget.textContent = accept || this._t("enable")
    this.confirmDialogTarget.showModal()
  }

  confirmAccept() {
    const onAccept = this._onConfirm
    this._closeConfirm()
    onAccept?.()
  }

  confirmCancel(event) {
    event?.preventDefault()
    this._closeConfirm()
  }

  _closeConfirm() {
    this._onConfirm = null
    if (this.confirmDialogTarget.open) this.confirmDialogTarget.close()
    const opener = this._confirmOpener
    this._confirmOpener = null
    if (opener && document.contains(opener)) opener.focus()
  }

  // ── Discard changes (P6.5) ────────────────────────────────────────────────

  discard() {
    if (!this.dirty) return
    this._confirm({ title: this._t("discard_title"), lead: this._t("discard_body"), accept: this._t("discard_confirm") }, () => {
      this.dirty = false // leaving on purpose: no unsaved-changes prompt
      window.location.assign(this.discardUrlValue)
    })
  }

  // ── Errors after a refused save (P6.5) ────────────────────────────────────

  _focusErrors() {
    if (!this.hasErrorSummaryTarget) return
    this.errorSummaryTarget.scrollIntoView({ block: "start" })
    this.errorSummaryTarget.focus({ preventScroll: true })
  }

  jumpToError(event) {
    const link  = event.currentTarget
    const group = this.groupTargets.find(g => g.dataset.group === link.dataset.section)
    const box   = this._checkboxFor(link.dataset.perm)
    if (!group || !box) return
    event.preventDefault()
    group.open = true
    if (group.style.display === "none") { // hidden by a search: clear it
      this.searchInputTarget.value = ""
      this.filterPermissions()
    }
    box.closest(".permission-card")?.scrollIntoView({ block: "center" })
    box.focus({ preventScroll: true })
  }

  // ── Search / filter ───────────────────────────────────────────────────────

  filterPermissions() {
    const query = this.searchInputTarget.value.trim().toLowerCase()
    let anyVisible = false

    this.groupTargets.forEach(group => {
      const cards = group.querySelectorAll(".permission-card")
      let groupHasMatch = false

      cards.forEach(card => {
        const name = (card.dataset.permName || "").toLowerCase()
        const match = !query || name.includes(query)
        card.style.display = match ? "" : "none"
        if (match) groupHasMatch = true
      })

      group.style.display = groupHasMatch ? "" : "none"
      if (groupHasMatch && query) group.open = true // show the matches inside collapsed groups
      if (groupHasMatch) anyVisible = true
    })

    this.noResultsTarget.style.display = anyVisible ? "none" : ""
    this._syncSectionSearch(query)
  }

  // ── Private helpers ───────────────────────────────────────────────────────

  _t(key, vars = {}) {
    return Object.entries(vars).reduce((text, [name, value]) => text.replaceAll(`%{${name}}`, value),
                                       this.labelsValue[key] || key)
  }

  _enforceDependencies(checkbox) {
    const perm = checkbox.dataset.perm
    if (!perm) return

    if (checkbox.checked) {
      // Auto-enable required dependencies.
      const deps = (this.depsValue[perm] || [])
      deps.forEach(dep => {
        const depCb = this._checkboxFor(dep)
        if (depCb && !depCb.checked) {
          depCb.checked = true
          this._syncScopeRow(depCb)
          this._highlightCard(depCb, "auto-enabled")
        }
      })
    } else {
      // Auto-disable permissions that depend on this one.
      const dependents = this._dependentsOf(perm)
      dependents.forEach(dependent => {
        const depCb = this._checkboxFor(dependent)
        if (depCb && depCb.checked) {
          depCb.checked = false
          this._syncScopeRow(depCb)
          this._highlightCard(depCb, "auto-disabled")
        }
      })
    }
  }

  // Build the reverse map lazily: dep → [permissions that need it]
  _dependentsOf(perm) {
    if (!this._dependentsCache) {
      this._dependentsCache = {}
      for (const [p, deps] of Object.entries(this.depsValue)) {
        deps.forEach(dep => {
          this._dependentsCache[dep] = this._dependentsCache[dep] || []
          this._dependentsCache[dep].push(p)
        })
      }
    }
    return this._dependentsCache[perm] || []
  }

  _checkboxFor(perm) {
    return this.checkboxTargets.find(cb => cb.dataset.perm === perm)
  }

  // Briefly pulse the card to indicate an automatic change.
  _highlightCard(checkbox, state) {
    const card = checkbox.closest(".permission-card")
    if (!card) return
    card.classList.add(`permission-card--${state}`)
    setTimeout(() => card.classList.remove(`permission-card--${state}`), 1400)
  }

  _syncGroupToggle(group) {
    const boxes  = [...group.querySelectorAll("[data-permission-role-form-target~='checkbox']")]
    const toggle = group.querySelector("[data-permission-role-form-target~='groupToggle']")
    if (!toggle) return
    const all  = boxes.every(b => b.checked)
    const some = boxes.some(b => b.checked)
    toggle.checked       = all
    toggle.indeterminate = !all && some
    const count = group.querySelector("[data-permission-role-form-target~='groupCount']")
    if (count && this.countLabelValue) {
      count.textContent = this.countLabelValue
        .replace("__SELECTED__", boxes.filter(b => b.checked).length)
        .replace("__TOTAL__", count.dataset.total)
    }
  }

  _syncSectionLinks() {
    this.sectionLinkTargets.forEach(link => {
      const group = this.groupTargets.find(g => g.dataset.group === link.dataset.section)
      if (!group) return
      const boxes = [...group.querySelectorAll("[data-permission-role-form-target~='checkbox']")]
      const count = link.querySelector("[data-role='count']")
      if (count) count.textContent = `${boxes.filter(b => b.checked).length}/${count.dataset.total}`
      const missing = boxes.some(b => b.checked && this._missingWarehouseScope(group, b.dataset.perm))
      link.classList.toggle("permission-section-nav__link--missing", missing)
      const warning = link.querySelector("[data-role='warning']")
      if (warning) warning.hidden = !missing
    })
  }

  _missingWarehouseScope(group, perm) {
    const row = [...group.querySelectorAll(".permission-scope-row--warehouse")].find(r => r.dataset.forPerm === perm)
    if (!row) return false
    const select = row.querySelector("select")
    if (!select) return true
    if (!select.value) return row.dataset.scopeOptional !== "true" // an optional scope may stay unset
    if (select.value !== "selected_warehouses") return false
    return !row.querySelector("input[data-scope-id]")
  }

  // While searching, sections without a match are dimmed and skipped; the
  // ones with matches stay reachable. Clearing the search restores them.
  _syncSectionSearch(query) {
    this.sectionLinkTargets.forEach(link => {
      const group  = this.groupTargets.find(g => g.dataset.group === link.dataset.section)
      const hidden = Boolean(query) && (!group || group.style.display === "none")
      link.classList.toggle("permission-section-nav__link--no-match", hidden)
      link.classList.toggle("permission-section-nav__link--match", Boolean(query) && !hidden)
      if (hidden) link.setAttribute("aria-disabled", "true")
      else link.removeAttribute("aria-disabled")
    })
  }

  _syncScopeRow(checkbox) {
    const perm = checkbox.dataset.perm
    if (!perm) return
    const row = this.scopeRowTargets.find(r => r.dataset.forPerm === perm)
    if (!row) return
    // A warehouse scope row is a chip that stays, saying "Not granted" (P6.2).
    if (row.classList.contains("permission-scope-row--warehouse")) return
    row.style.display = checkbox.checked ? "" : "none"
  }

  _syncAllScopeRows() {
    this.checkboxTargets.forEach(cb => this._syncScopeRow(cb))
  }
}

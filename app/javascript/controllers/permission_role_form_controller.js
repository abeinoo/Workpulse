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
//
// 2026-12-06 — two-panel layout: a sidebar of permission areas (sectionLink)
// and one panel shown at a time (group targets + Role details). Switching
// areas only shows and hides panels: every field stays in the form, so
// nothing unsaved is lost. A search shows every panel with a match (its
// header names the area); "Show in area" or a sidebar link leaves the
// search and opens that area, highlighting the matches. Each area's switch
// is its "All" toggle: on when any of its permissions is selected.
const CONFIRM_THRESHOLD = 10

export default class extends Controller {
  static targets = ["group", "groupToggle", "checkbox", "scopeRow", "scopeSelect",
                    "searchInput", "groupsContainer", "noResults",
                    "roleTypeSelect", "applyDefaultsBtn", "scopeNotice", "groupCount", "unsaved",
                    "sectionLink", "discardButton", "errorSummary",
                    "confirmDialog", "confirmTitle", "confirmLead", "confirmBroad", "confirmCount", "confirmList",
                    "confirmButton", "confirmOther", "confirmOtherCount", "confirmOtherList",
                    "detailsPanel", "inventoryModule", "nav", "navCurrent", "overallCount",
                    "header", "title"]
  static values  = { deps: Object, defaults: Object, countLabel: String, labels: Object, broad: Array,
                     discardUrl: String, initiallyDirty: Boolean, overallLabel: String,
                     active: String, newTitle: String }

  connect() {
    this.dirty = false
    this.updateAllGroupToggles()
    this._syncApplyDefaultsBtn()
    if (this.initiallyDirtyValue) this._setDirty(true) // a refused save: the form holds unsaved input
    this._beforeUnload = (event) => { if (this.dirty) { event.preventDefault(); event.returnValue = "" } }
    this._beforeVisit  = (event) => {
      if (this.dirty && !window.confirm(this.unsavedTarget?.dataset.leaveConfirm || "")) event.preventDefault()
    }
    window.addEventListener("beforeunload", this._beforeUnload)
    document.addEventListener("turbo:before-visit", this._beforeVisit)
    this._savedTitle = this.hasTitleTarget ? this.titleTarget.textContent.trim() : ""
    this._observeHeader()
    this._renderPanels()
    this._focusErrors()
  }

  disconnect() {
    window.removeEventListener("beforeunload", this._beforeUnload)
    document.removeEventListener("turbo:before-visit", this._beforeVisit)
    this._headerObserver?.disconnect()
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
    } else {
      // Turning an area off clears every permission selected in it. Asked
      // first when only some are selected (one might expect "select all"),
      // or when permissions in other areas depend on them and go too.
      const removing = this._disabling(group)
      if (removing.partial || removing.others.length > 0) {
        event.stopPropagation()   // not applied (yet): no form change
        this._syncGroupToggle(group) // the switch shows the real state again
        this._confirmDisable(group, removing, this._t("disable_accept"), () => {
          this._applyGroup(group, false)
          this._afterProgrammaticChange()
        })
        return
      }
    }
    this._applyGroup(group, toggle.checked)
  }

  // What clearing an area removes: its selected permissions and — exactly as
  // _enforceDependencies does on each of them — the selected permissions of
  // other areas that directly require one of them.
  _disabling(group) {
    const boxes   = [...group.querySelectorAll("[data-permission-role-form-target~='checkbox']")]
    const own     = new Set(boxes.map(cb => cb.dataset.perm))
    const inGroup = boxes.filter(cb => cb.checked).map(cb => cb.dataset.perm)
    const others  = []
    inGroup.forEach(perm => this._dependentsOf(perm).forEach(dependent => {
      if (own.has(dependent) || others.includes(dependent)) return
      if (this._checkboxFor(dependent)?.checked) others.push(dependent)
    }))
    return { inGroup, others, partial: inGroup.length > 0 && inGroup.length < boxes.length }
  }

  _confirmDisable(group, { inGroup, others }, accept, onAccept) {
    const area = group.querySelector(".permission-group__title")?.textContent.trim() || ""
    this._confirm({
      mode: "disable", title: this._t("disable_title", { group: area }), lead: this._t("disable_body"), accept,
      perms: inGroup, countText: this._t("disable_count", { count: inGroup.length }), others
    }, onAccept)
  }

  _applyGroup(group, checked) {
    let changed = 0
    group.querySelectorAll("[data-permission-role-form-target~='checkbox']")
         .forEach(cb => {
           if (cb.checked !== checked) {
             cb.checked = checked
             this._enforceDependencies(cb)
             this._syncScopeRow(cb)
             changed += 1
           }
         })
    return changed
  }

  // The panel's Select all / Deselect all buttons: the same as its switch
  // (dependencies, confirmation before 10+ or a broad permission).
  selectGroup(event) {
    const group    = event.currentTarget.closest("[data-permission-role-form-target~='group']")
    const boxes    = [...group.querySelectorAll("[data-permission-role-form-target~='checkbox']")]
    const enabling = this._enabling(boxes.filter(cb => !cb.checked).map(cb => cb.dataset.perm))
    const apply    = () => { if (this._applyGroup(group, true)) this._afterProgrammaticChange() }
    if (this._needsConfirm(enabling)) this._confirm({ perms: enabling }, apply)
    else apply()
  }

  deselectGroup(event) {
    const group    = event.currentTarget.closest("[data-permission-role-form-target~='group']")
    const apply    = () => { if (this._applyGroup(group, false)) this._afterProgrammaticChange() }
    // An explicit "Deselect all" asks only when other areas lose permissions.
    const removing = this._disabling(group)
    if (removing.others.length > 0) this._confirmDisable(group, removing, this._t("deselect_accept"), apply)
    else apply()
  }

  // The folded inventory tools line copies the live summary's two facts.
  syncInventoryTools(event) {
    const tools = event.currentTarget
    const { enabledText, warnings, warningText } = event.detail || {}
    const status = tools.querySelector("[data-role='tools-status']")
    const warn   = tools.querySelector("[data-role='tools-warn']")
    if (status && enabledText) status.textContent = enabledText
    if (warn) {
      warn.hidden = !warnings
      const text = warn.querySelector("[data-role='text']")
      if (text && warningText) text.textContent = warningText
    }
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

  // ── Area navigation (sidebar) ─────────────────────────────────────────────
  // Display only: each link shows its area's selected / total count, a dot
  // while any of them is selected, and (inventory) warns while a selected
  // warehouse-scoped permission still lacks a scope the server would accept
  // (none chosen, or Selected warehouses with none ticked). The server
  // refuses those regardless.

  // A sidebar link (or a live-summary link): show that area. Leaves a search.
  jumpToSection(event) {
    event.preventDefault()
    const key = event.currentTarget.dataset.section
    if (!this._panel(key)) return
    if (this._searching()) this.clearSearch()
    this._activate(key, { focus: true })
    this._closeNav()
  }

  // On a narrow screen the sidebar folds behind a button.
  toggleNav(event) {
    const open = !this.navTarget.classList.contains("role-nav--open")
    this.navTarget.classList.toggle("role-nav--open", open)
    event?.currentTarget?.setAttribute("aria-expanded", String(open))
  }

  _closeNav() {
    if (!this.hasNavTarget) return
    this.navTarget.classList.remove("role-nav--open")
    this.navTarget.querySelector(".role-nav__toggle")?.setAttribute("aria-expanded", "false")
  }

  // The header's title follows the Name field as it is typed.
  syncTitle(event) {
    if (!this.hasTitleTarget) return
    this.titleTarget.textContent = event.currentTarget.value.trim() || this._savedTitle || this.newTitleValue
  }

  _panels() {
    return [...(this.hasDetailsPanelTarget ? [this.detailsPanelTarget] : []), ...this.groupTargets]
  }

  _panel(key) {
    if (key === "details") return this.hasDetailsPanelTarget ? this.detailsPanelTarget : null
    return this.groupTargets.find(g => g.dataset.group === key) || null
  }

  _activate(key, { focus = false } = {}) {
    const panel = this._panel(key)
    if (!panel) return
    this.activeValue = key
    this._renderPanels()
    this._bringIntoView(panel)
    if (focus) panel.focus({ preventScroll: true })
  }

  // Which panels show: the active one, or — while searching — every one with
  // a match. The inventory module (its introduction, summary and bulk bar)
  // shows with any of its sections.
  _renderPanels() {
    const searching = this._searching()
    const active    = this._panel(this.activeValue) || this._panels()[0]
    this._panels().forEach(panel => {
      panel.hidden = searching ? !(Number(panel.dataset.matches) > 0) : panel !== active
    })
    if (this.hasInventoryModuleTarget) {
      this.inventoryModuleTarget.hidden =
        !this.groupTargets.some(g => !g.hidden && this.inventoryModuleTarget.contains(g))
    }
    this.element.classList.toggle("role-editor--searching", searching)
    this.sectionLinkTargets.forEach(link => {
      if (!searching && active && link.dataset.section === (active.dataset.group || "details")) link.setAttribute("aria-current", "true")
      else link.removeAttribute("aria-current")
    })
    if (this.hasNavCurrentTarget) {
      const link = this.sectionLinkTargets.find(l => l.dataset.section === (active?.dataset.group || "details"))
      this.navCurrentTarget.textContent = link?.querySelector(".role-nav__name")?.textContent?.trim() || ""
    }
  }

  // Scrolls back up to the panel's top when it starts above the header.
  _bringIntoView(element, block = "start") {
    const header = this.hasHeaderTarget ? this.headerTarget.getBoundingClientRect().bottom : 0
    const rect   = element.getBoundingClientRect()
    if (block === "center") {
      if (rect.top < header || rect.bottom > window.innerHeight) {
        window.scrollBy(0, rect.top - header - Math.max(0, (window.innerHeight - header - rect.height) / 2))
      }
    } else if (rect.top < header || rect.top > window.innerHeight) {
      window.scrollBy(0, rect.top - header - 12)
    }
  }

  // The sticky header's height, for the sticky sidebar beneath it.
  _observeHeader() {
    if (!this.hasHeaderTarget || !("ResizeObserver" in window)) return
    this._headerObserver = new ResizeObserver(() => {
      this.element.style.setProperty("--role-editor-header-h", `${this.headerTarget.offsetHeight}px`)
    })
    this._headerObserver.observe(this.headerTarget)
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

  // mode "disable" (2026-12-06): perms are the permissions being cleared,
  // others those of other areas cleared with them (shown with their area).
  _confirm({ title, lead, perms = [], accept, mode = "enable", countText, others = [] }, onAccept) {
    if (!this.hasConfirmDialogTarget) return onAccept()
    const disabling = mode === "disable"
    const broad = !disabling && perms.some(perm => this.broadValue.includes(perm))
    this._onConfirm = onAccept
    this._confirmOpener = document.activeElement
    this.confirmTitleTarget.textContent = title || (broad ? this._t("broad_title") : this._t("enable_title"))
    this.confirmLeadTarget.textContent = lead || ""
    this.confirmLeadTarget.hidden = !lead
    this.confirmBroadTarget.hidden = !broad
    this.confirmCountTarget.textContent = countText || this._t("enable_count", { count: perms.length })
    this.confirmCountTarget.hidden = perms.length === 0
    const ordered = [...perms.filter(p => this.broadValue.includes(p)), ...perms.filter(p => !this.broadValue.includes(p))]
    this.confirmListTarget.replaceChildren(...ordered.map(perm => this._confirmItem(perm)))
    this.confirmListTarget.hidden = perms.length === 0
    if (this.hasConfirmOtherTarget) {
      this.confirmOtherTarget.hidden = others.length === 0
      this.confirmOtherCountTarget.textContent = this._t("disable_others", { count: others.length })
      this.confirmOtherListTarget.replaceChildren(...others.map(perm => this._confirmItem(perm, { withArea: true })))
    }
    this.confirmButtonTarget.textContent = accept || this._t("enable")
    this.confirmButtonTarget.classList.toggle("btn-danger", disabling)
    this.confirmButtonTarget.classList.toggle("btn-primary", !disabling)
    this.confirmDialogTarget.showModal()
  }

  _confirmItem(perm, { withArea = false } = {}) {
    const box = this._checkboxFor(perm)
    const li  = document.createElement("li")
    li.textContent = box?.dataset.label || perm
    li.dataset.perm = perm
    if (withArea) {
      const area = box?.closest("[data-permission-role-form-target~='group']")?.querySelector(".permission-group__title")
      if (area) {
        const span = document.createElement("span")
        span.className = "role-dialog__area"
        span.textContent = area.textContent.trim()
        li.append(" ", span)
      }
    }
    return li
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
    if (this._searching()) this.clearSearch()
    this._activate(group.dataset.group)
    const card = box.closest(".permission-card")
    if (card) this._bringIntoView(card, "center")
    box.focus({ preventScroll: true })
  }

  // ── Search / filter ───────────────────────────────────────────────────────

  // Searches every area at once: each panel with a match shows, its header
  // naming the area, with only its matching rows. Not a form change.
  filterPermissions() {
    const query = this._query()
    let anyVisible = false

    this.groupTargets.forEach(group => {
      let matches = 0
      group.querySelectorAll(".permission-card").forEach(card => {
        const match = !query || (card.dataset.permName || "").toLowerCase().includes(query)
        card.style.display = match ? "" : "none"
        if (match) matches += 1
      })
      group.dataset.matches = query ? String(matches) : ""
      const show = group.querySelector("[data-role='show-in-group']")
      if (show) show.hidden = !query || matches === 0
      if (matches) anyVisible = true
    })

    this.noResultsTarget.style.display = !query || anyVisible ? "none" : ""
    this._renderPanels()
    this._syncSectionSearch(query)
  }

  clearSearch() {
    if (!this.hasSearchInputTarget) return
    this.searchInputTarget.value = ""
    this.filterPermissions()
  }

  // "Show in area" on a search result's panel: leave the search, open the
  // area and highlight the permissions that matched.
  showFromSearch(event) {
    const group = event.currentTarget.closest("[data-permission-role-form-target~='group']")
    if (!group) return
    const found = [...group.querySelectorAll(".permission-card")].filter(card => card.style.display !== "none")
    this.clearSearch()
    this._activate(group.dataset.group)
    found.forEach(card => {
      card.classList.add("permission-card--found")
      setTimeout(() => card.classList.remove("permission-card--found"), 2400)
    })
    const first = found[0]
    if (!first) return
    this._bringIntoView(first, "center")
    first.querySelector("[data-permission-role-form-target~='checkbox']")?.focus({ preventScroll: true })
  }

  _query() {
    return this.hasSearchInputTarget ? this.searchInputTarget.value.trim().toLowerCase() : ""
  }

  _searching() {
    return this._query() !== ""
  }

  // ── Private helpers ───────────────────────────────────────────────────────

  _t(key, vars = {}) {
    return Object.entries(vars).reduce((text, [name, value]) => text.replaceAll(`%{${name}}`, value),
                                       this.labelsValue[key] || key)
  }

  _enforceDependencies(checkbox) {
    const perm = checkbox.dataset.perm
    if (!perm) return

    // Dependencies can chain (e.g. self_approve_stock_transfers → approve_stock_transfers
    // → view_stock_transfers), so both directions follow the chain to its end.
    if (checkbox.checked) {
      this._enableRequirements(perm, new Set([ perm ]))
    } else {
      this._disableDependents(perm, new Set([ perm ]))
    }
  }

  // Auto-enable every permission `perm` requires, transitively.
  _enableRequirements(perm, seen) {
    (this.depsValue[perm] || []).forEach(dep => {
      if (seen.has(dep)) return
      seen.add(dep)
      const depCb = this._checkboxFor(dep)
      if (depCb && !depCb.checked) {
        depCb.checked = true
        this._syncScopeRow(depCb)
        this._highlightCard(depCb, "auto-enabled")
      }
      this._enableRequirements(dep, seen)
    })
  }

  // Auto-disable every permission that depends on `perm`, transitively.
  _disableDependents(perm, seen) {
    this._dependentsOf(perm).forEach(dependent => {
      if (seen.has(dependent)) return
      seen.add(dependent)
      const depCb = this._checkboxFor(dependent)
      if (depCb && depCb.checked) {
        depCb.checked = false
        this._syncScopeRow(depCb)
        this._highlightCard(depCb, "auto-disabled")
      }
      this._disableDependents(dependent, seen)
    })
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
    // The area's switch: on while any of its permissions is selected.
    const some = boxes.some(b => b.checked)
    toggle.checked       = some
    toggle.indeterminate = false
    group.classList.toggle("permission-group--on", some)
    const status = group.querySelector("[data-role='status']")
    if (status) status.textContent = some ? status.dataset.on : status.dataset.off
    const count = group.querySelector("[data-permission-role-form-target~='groupCount']")
    if (count && this.countLabelValue) {
      count.textContent = this.countLabelValue
        .replace("__SELECTED__", boxes.filter(b => b.checked).length)
        .replace("__TOTAL__", count.dataset.total)
    }
  }

  _syncSectionLinks() {
    if (this.hasOverallCountTarget && this.overallLabelValue) {
      const perms = new Set(this.checkboxTargets.map(b => b.dataset.perm))
      const on    = new Set(this.checkboxTargets.filter(b => b.checked).map(b => b.dataset.perm))
      this.overallCountTarget.textContent = this.overallLabelValue.replace("__SELECTED__", on.size).replace("__TOTAL__", perms.size)
    }
    this.sectionLinkTargets.forEach(link => {
      const group = this.groupTargets.find(g => g.dataset.group === link.dataset.section)
      if (!group) return
      const boxes = [...group.querySelectorAll("[data-permission-role-form-target~='checkbox']")]
      const selected = boxes.filter(b => b.checked).length
      link.classList.toggle("role-nav__item--on", selected > 0)
      const count = link.querySelector("[data-role='count']")
      if (count) count.textContent = `${selected}/${count.dataset.total}`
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

  // While searching, areas without a match are dimmed; the ones with
  // matches are marked. Clearing the search restores them.
  _syncSectionSearch(query) {
    this.sectionLinkTargets.forEach(link => {
      const group  = this.groupTargets.find(g => g.dataset.group === link.dataset.section)
      const hidden = Boolean(query) && (!group || !(Number(group.dataset.matches) > 0))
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

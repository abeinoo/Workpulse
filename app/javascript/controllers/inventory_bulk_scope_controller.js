import { Controller } from "@hotwired/stimulus"
import { rowFor, scopeSelect, scopeIds, writeScopeIds, scopeAllowed, offeredOptions, isActive, isGranted,
         warehouseName } from "lib/inventory_scope_fields"

// P6.4 (2026-11-29): bulk warehouse scope for several inventory permissions.
//
// Bulk mode shows an "Include" control on each warehouse-scoped row — a
// separate control, never a grant: it is ignored by the form (data-form-ignore),
// enabled only while the permission is granted, and kept across search and
// section navigation. "Choose scope…" opens a dialog: a scope (All grantable
// warehouses / Selected warehouses / Branch warehouse where the editor may
// choose it), then a PREVIEW that never touches the form.
//
// Every included permission is judged ON ITS OWN, against the warehouses the
// shared picker offers for it (OrganizationAccess::RoleWarehouseScopes
// .options_for): All grantable resolves to that permission's own explicit
// list (future warehouses are never included); Selected warehouses must all
// be grantable for EVERY included permission. If any permission cannot take
// the scope, the WHOLE change is blocked and each problem is listed — nothing
// is trimmed to fit, nothing is partially applied, no scopes are merged. An
// inactive warehouse a permission already has is kept (the server's rule),
// and shown as kept. Apply writes only the rows' existing fields and fires one
// change event (unsaved changes, chips, summary, warnings follow). The role
// is never saved from here; the server validates everything on save.
export default class extends Controller {
  static targets = ["module", "startButton", "bar", "count", "chooseButton", "target", "targetLabel",
                    "dialog", "targetsLine", "configureStep", "kind", "listPanel", "search", "option", "configureError",
                    "previewStep", "blocked", "blockedList", "differs", "previewBody", "applyButton"]
  static values  = { labels: Object }

  connect() {
    this.active = false
  }

  // ── Bulk mode ─────────────────────────────────────────────────────────────

  start() {
    this.active = true
    this.startButtonTarget.hidden = true
    this.barTarget.hidden = false
    this.targetLabelTargets.forEach(label => { label.hidden = false })
    this.moduleTarget.classList.add("is-bulk-mode")
    this.sync()
    this.barTarget.querySelector("button:not([disabled])")?.focus()
  }

  exit() {
    this.active = false
    this.targetTargets.forEach(box => { box.checked = false })
    this.targetLabelTargets.forEach(label => { label.hidden = true })
    this.barTarget.hidden = true
    this.startButtonTarget.hidden = false
    this.moduleTarget.classList.remove("is-bulk-mode")
    this.startButtonTarget.focus()
  }

  clearTargets() {
    this.targetTargets.forEach(box => { box.checked = false })
    this.sync()
  }

  targetChanged(event) {
    event.stopPropagation() // never a form change
    this.sync()
  }

  // After any form refresh: only granted permissions may be included.
  sync() {
    if (!this.hasBarTarget) return
    this.targetTargets.forEach(box => {
      const granted = isGranted(this.element, box.dataset.bulkPerm)
      box.disabled = !granted
      if (!granted) box.checked = false
    })
    const count = this._targets().length
    this.countTarget.textContent = this._t("included", { count })
    this.chooseButtonTarget.disabled = count === 0
  }

  // ── Dialog: configure ─────────────────────────────────────────────────────

  choose() {
    if (this._targets().length === 0) return
    this.kindTargets.forEach(radio => { radio.checked = false })
    this.optionTargets.forEach(option => {
      option.hidden = false
      option.querySelector("input").checked = false
    })
    this.searchTarget.value = ""
    this.listPanelTarget.hidden = true
    this.configureErrorTarget.hidden = true
    this.targetsLineTarget.textContent = this._t("targets", { count: this._targets().length })
    this._showStep("configure")
    this.opener = document.activeElement
    this.dialogTarget.showModal()
    this.kindTargets.find(radio => !radio.disabled)?.focus()
  }

  chooseKind(event) {
    event.stopPropagation()
    this.listPanelTarget.hidden = this._kind() !== "selected_warehouses"
    this.configureErrorTarget.hidden = true
  }

  filter(event) {
    event?.stopPropagation()
    const query = this.searchTarget.value.trim().toLowerCase()
    this.optionTargets.forEach(option => { option.hidden = Boolean(query) && !(option.dataset.search || "").includes(query) })
  }

  // ── Dialog: preview ───────────────────────────────────────────────────────

  preview() {
    const kind = this._kind()
    if (!kind) return this._configureError(this._t("choose_scope"))
    if (kind === "selected_warehouses" && this._chosenIds().length === 0) return this._configureError(this._t("choose_warehouse"))

    this.plan = this._plan(kind, this._chosenIds())
    this._renderPreview(this.plan)
    this._showStep("preview")
    ;(this.plan.problems.length ? this.blockedTarget : this.applyButtonTarget).focus?.()
  }

  back() {
    this._showStep("configure")
    this.kindTargets.find(radio => radio.checked)?.focus()
  }

  apply() {
    // Re-plan from the live form: the preview is only applied as previewed.
    const plan = this.plan && this._plan(this.plan.kind, this.plan.chosen)
    if (!plan || plan.problems.length) return

    let firstChanged = null
    plan.rows.filter(entry => entry.changed).forEach(entry => {
      const select = scopeSelect(entry.row)
      select.value = entry.proposed.kind
      writeScopeIds(entry.row, entry.proposed.ids)
      firstChanged ||= select
    })
    if (firstChanged) this._log(plan)
    this._closeDialog()
    this.exit()
    if (firstChanged) firstChanged.dispatchEvent(new Event("change", { bubbles: true })) // one refresh, marks the form changed
  }

  cancel(event) {
    event?.preventDefault()
    this._closeDialog()
  }

  closed() {
    if (this.plan || this.opener) this._closeDialog()
  }

  // ── Planning (pure: reads the form, never writes it) ──────────────────────

  _plan(kind, chosen) {
    const targets = this._targets()
    const problems = []
    const rows = targets.map(perm => {
      const row     = rowFor(this.element, perm)
      const name    = row.dataset.permissionName || perm
      const offered = offeredOptions(this.element, perm)
      const offeredIds = offered.map(o => o.dataset.id)
      const activeIds  = offered.filter(isActive).map(o => o.dataset.id)
      const current = { kind: scopeSelect(row).value, ids: scopeIds(row) }
      const keptInactive = current.ids.filter(id => offeredIds.includes(id) && !activeIds.includes(id))
      let proposed
      let notOffered = []

      if (kind === "branch_warehouse") {
        if (!scopeAllowed(row, "branch_warehouse")) problems.push(this._t("blocked_branch", { permission: name }))
        proposed = { kind: "branch_warehouse", ids: current.ids }
      } else if (kind === "all_grantable") {
        if (activeIds.length === 0) problems.push(this._t("blocked_none", { permission: name }))
        proposed = { kind: "selected_warehouses", ids: offeredIds.filter(id => activeIds.includes(id) || keptInactive.includes(id)) }
      } else {
        const refused = chosen.filter(id => !activeIds.includes(id))
        if (refused.length) {
          problems.push(this._t("blocked_not_grantable", { permission: name, names: this._names(refused) }))
        }
        proposed = { kind: "selected_warehouses", ids: offeredIds.filter(id => chosen.includes(id) || keptInactive.includes(id)) }
      }
      const changed = proposed.kind !== current.kind || proposed.ids.join(" ") !== current.ids.join(" ")
      return { perm, row, name, current, proposed, changed, activeIds, keptInactive, notOffered }
    })

    // All grantable: show where the permissions' own lists differ (never merged).
    let differs = false
    if (kind === "all_grantable") {
      const union = [...new Set(rows.flatMap(entry => entry.activeIds))]
      rows.forEach(entry => { entry.notOffered = union.filter(id => !entry.activeIds.includes(id)) })
      differs = rows.some(entry => entry.notOffered.length > 0)
    }
    return { kind, chosen, rows, problems, differs }
  }

  _renderPreview(plan) {
    this.blockedTarget.hidden = plan.problems.length === 0
    this.blockedListTarget.replaceChildren(...plan.problems.map(text => this._el("li", text)))
    this.differsTarget.hidden = !plan.differs
    this.applyButtonTarget.disabled = plan.problems.length > 0

    this.previewBodyTarget.replaceChildren(...plan.rows.map(entry => {
      const tr = document.createElement("tr")
      tr.dataset.testid = `bulk-preview-row-${entry.perm}`
      tr.dataset.changed = entry.changed
      const nameCell = document.createElement("th")
      nameCell.scope = "row"
      nameCell.textContent = entry.name
      const after = this._el("td", this._describe(entry.proposed))
      after.append(this._el("span", entry.changed ? this._t("changed") : this._t("unchanged"),
                            `bulk-scope__change bulk-scope__change--${entry.changed ? "yes" : "no"}`))
      if (entry.notOffered.length) after.append(this._el("span", this._t("not_offered", { names: this._names(entry.notOffered) }), "bulk-scope__note"))
      if (entry.keptInactive.length) after.append(this._el("span", this._t("kept_inactive", { names: this._names(entry.keptInactive) }), "bulk-scope__note"))
      tr.append(nameCell, this._el("td", this._describe(entry.current)), after)
      return tr
    }))
  }

  // ── Helpers ───────────────────────────────────────────────────────────────

  _targets() {
    return this.targetTargets.filter(box => box.checked && !box.disabled).map(box => box.dataset.bulkPerm)
  }

  _kind() {
    return this.kindTargets.find(radio => radio.checked && !radio.disabled)?.value || null
  }

  _chosenIds() {
    return this.optionTargets.map(option => option.querySelector("input"))
               .filter(box => box.checked && !box.disabled).map(box => box.value)
  }

  _describe({ kind, ids }) {
    const kinds = this.labelsValue.kinds || {}
    if (!kind) return this._t("no_scope")
    if (kind === "branch_warehouse") return kinds.branch_warehouse
    return `${kinds.selected_warehouses}: ${ids.length ? this._names(ids) : "—"}`
  }

  _names(ids) {
    return ids.map(id => warehouseName(this.element, id)).join(", ")
  }

  _log(plan) {
    const log = this.element.querySelector("[data-role='bulk-log']")
    if (!log) return
    const scope = plan.kind === "all_grantable" ? this._t("all_grantable") : this.labelsValue.kinds?.[plan.kind]
    const names = plan.rows.filter(entry => entry.changed).map(entry => entry.name).join(", ")
    log.append(this._el("li", this._t("log", { scope, permissions: names })))
  }

  _configureError(text) {
    this.configureErrorTarget.textContent = text
    this.configureErrorTarget.hidden = false
  }

  _showStep(step) {
    this.configureStepTarget.hidden = step !== "configure"
    this.previewStepTarget.hidden = step !== "preview"
  }

  _closeDialog() {
    if (this.dialogTarget.open) this.dialogTarget.close()
    this.plan = null
    const opener = this.opener
    this.opener = null
    if (opener && document.contains(opener) && !opener.hidden) opener.focus()
  }

  _el(tag, text, className) {
    const el = document.createElement(tag)
    el.textContent = text
    if (className) el.className = className
    return el
  }

  _t(key, vars = {}) {
    return Object.entries(vars).reduce((text, [name, value]) => text.replaceAll(`%{${name}}`, value),
                                       this.labelsValue[key] || key)
  }
}

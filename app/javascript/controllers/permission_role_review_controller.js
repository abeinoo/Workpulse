import { Controller } from "@hotwired/stimulus"
import { scopeRows, scopeSelect, scopeIds, scopeState, isGranted, warehouseName } from "lib/inventory_scope_fields"

// P6.5 (2026-11-29): "Review changes" — the form's pending changes against the
// role AS SAVED (a snapshot rendered by the server: PermissionRolesHelper
// #role_form_snapshot). Read-only: it never writes to the form. Each
// permission's scope is shown on its own — never merged. Bulk scope changes
// applied in this form (inventory-bulk-scope's log) and scope warnings (the
// states the server refuses) are listed too. Closing returns to the form.
export default class extends Controller {
  static targets = ["dialog", "body"]
  static values  = { snapshot: Object, labels: Object }

  open(event) {
    this.opener = event?.currentTarget || document.activeElement
    this.bodyTarget.replaceChildren(...this._blocks())
    this.dialogTarget.showModal()
  }

  close(event) {
    event?.preventDefault()
    if (this.dialogTarget.open) this.dialogTarget.close()
    this.opener?.focus()
    this.opener = null
  }

  // ── Building the review ───────────────────────────────────────────────────

  _blocks() {
    const saved   = this.snapshotValue
    const boxes   = this._grantBoxes()
    const current = new Set(boxes.filter(b => b.checked).map(b => b.dataset.perm))
    const before  = new Set((saved.permissions || []).filter(perm => boxes.some(b => b.dataset.perm === perm)))
    const enabled  = boxes.filter(b => current.has(b.dataset.perm) && !before.has(b.dataset.perm))
    const disabled = boxes.filter(b => !current.has(b.dataset.perm) && before.has(b.dataset.perm))
    const blocks = []

    if (saved.new) blocks.push(this._note(this._t("review_new"), "role-review__note"))

    const details = this._detailChanges(saved)
    if (details.length) blocks.push(this._block("details", this._t("review_details"), details))

    const broad = []
    if (enabled.some(b => b.dataset.perm === "manage_inventory")) broad.push(this._t("review_broad_on"))
    if (disabled.some(b => b.dataset.perm === "manage_inventory")) broad.push(this._t("review_broad_off"))
    if (broad.length) blocks.push(this._block("broad", this._t("review_broad"), broad, "role-review__block--warn"))

    if (enabled.length) blocks.push(this._block("enabled", this._t("review_enabled"), enabled.map(b => this._permissionLine(b))))
    if (disabled.length) blocks.push(this._block("disabled", this._t("review_disabled"), disabled.map(b => this._permissionLine(b))))

    const scopes = this._scopeChanges(saved, current, before)
    if (scopes.length) blocks.push(this._block("scopes", this._t("review_scopes"), scopes))

    const bulk = [...this.element.querySelectorAll("[data-role='bulk-log'] li")].map(li => li.textContent)
    if (bulk.length) blocks.push(this._block("bulk", this._t("review_bulk"), bulk))

    const warnings = scopeRows(this.element)
      .filter(row => ["missing", "empty"].includes(scopeState(this.element, row)))
      .map(row => row.dataset.permissionName || row.dataset.forPerm)
    if (warnings.length) blocks.push(this._block("warnings", this._t("review_warnings"), warnings, "role-review__block--warn"))

    if (blocks.length === 0 || (blocks.length === 1 && saved.new && !enabled.length && !details.length)) {
      blocks.push(this._note(this._t("review_none"), "role-review__none"))
    }
    return blocks
  }

  _detailChanges(saved) {
    const lines = []
    const field = (name) => this.element.querySelector(`[name='permission_role[${name}]']`)
    const none  = this._t("review_none_value")
    const name = field("name")?.value ?? ""
    const description = field("description")?.value ?? ""
    const workspace = field("workspace")?.value ?? ""
    if (name !== saved.name) lines.push(`${this._t("review_name")}: ${saved.name || none} → ${name || none}`)
    if (description !== saved.description) lines.push(`${this._t("review_description")}: ${saved.description || none} → ${description || none}`)
    if (!saved.new && workspace !== saved.workspace) {
      const label = (value) => this.labelsValue.workspaces?.[value] || value || none
      lines.push(`${this._t("review_workspace")}: ${label(saved.workspace)} → ${label(workspace)}`)
    }
    return lines
  }

  // Scope changes of permissions enabled now (new ones included), each alone.
  _scopeChanges(saved, current, before) {
    const lines = []
    const savedScopes = saved.scopes || {}
    const savedIds    = saved.selections || {}

    scopeRows(this.element).forEach(row => {
      const perm = row.dataset.forPerm
      if (!current.has(perm) || !isGranted(this.element, perm)) return
      const now  = { kind: scopeSelect(row).value, ids: scopeIds(row) }
      const then = before.has(perm) ? { kind: savedScopes[perm] || "", ids: savedIds[perm] || [] } : null
      if (!then && !now.kind) return // newly enabled without a scope: listed under the warnings
      if (then && then.kind === now.kind && (now.kind !== "selected_warehouses" || this._sameIds(then.ids, now.ids))) return
      lines.push(`${row.dataset.permissionName || perm}: ${then ? this._describe(then) : this._t("review_none_value")} → ${this._describe(now)}`)
    })

    // Data scopes of the other permissions (self / branch / area / business).
    this.element.querySelectorAll("select[name^='permission_role[permission_scopes]']:not([data-role='scope-value'])").forEach(select => {
      const perm = select.name.match(/\[permission_scopes\]\[(.+)\]/)?.[1]
      if (!perm || !current.has(perm)) return
      const thenValue = before.has(perm) ? (savedScopes[perm] || "") : null
      if (thenValue !== null && thenValue === select.value) return
      const text  = (value) => [...select.options].find(o => o.value === value)?.textContent?.trim() || this._t("review_none_value")
      const label = this._grantBoxes().find(b => b.dataset.perm === perm)?.dataset.label || perm
      lines.push(`${label}: ${thenValue === null ? this._t("review_none_value") : text(thenValue)} → ${text(select.value)}`)
    })
    return lines
  }

  _describe({ kind, ids }) {
    const kinds = this.labelsValue.kinds || {}
    if (!kind) return this._t("no_scope")
    if (kind === "branch_warehouse") return kinds.branch_warehouse
    const names = ids.map(id => warehouseName(this.element, id))
    return `${kinds.selected_warehouses}: ${names.length ? names.join(", ") : this._t("review_none_value")}`
  }

  _sameIds(a, b) {
    return [...a].map(String).sort().join(" ") === [...b].map(String).sort().join(" ")
  }

  _permissionLine(box) {
    const group = box.closest("[data-permission-role-form-target~='group']")?.querySelector(".permission-group__title")?.textContent?.trim()
    return group ? `${box.dataset.label} — ${group}` : box.dataset.label
  }

  _grantBoxes() {
    return [...this.element.querySelectorAll("input[type='checkbox'][data-permission-role-form-target~='checkbox']")]
  }

  // ── DOM helpers ───────────────────────────────────────────────────────────

  _block(key, title, lines, extraClass = "") {
    const section = document.createElement("section")
    section.className = `role-review__block ${extraClass}`.trim()
    section.dataset.testid = `review-${key}`
    const heading = document.createElement("h3")
    heading.className = "role-review__title"
    heading.textContent = title
    const list = document.createElement("ul")
    list.className = "role-review__list"
    lines.forEach(line => {
      const li = document.createElement("li")
      li.textContent = line
      list.append(li)
    })
    section.append(heading, list)
    return section
  }

  _note(text, className) {
    const p = document.createElement("p")
    p.className = className
    p.textContent = text
    return p
  }

  _t(key) {
    return this.labelsValue[key] || key
  }
}

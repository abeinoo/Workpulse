import { Controller } from "@hotwired/stimulus"

// Stock Issue beneficiary (Inventory::IssueAttribution, decision 2026-12-02).
// Presentation only — the server resolves and enforces every rule:
//   * the chosen warehouse is branch-owned (its <option> / the fixed field
//     carries data-owner) → the owner is shown read-only, no choice is sent;
//   * otherwise (central) → a required beneficiary select (no default) with an
//     explicit Unallocated option, and a required reason only for Unallocated.
export default class extends Controller {
  static targets = ["warehouse", "owner", "ownerName", "choice", "select", "reason", "reasonInput"]

  connect() { this.sync() }

  sync() {
    const owner = this.currentOwner()
    const central = this.hasWarehouse() && owner === ""

    this.toggle(this.ownerTarget, owner !== "")
    if (this.hasOwnerNameTarget) this.ownerNameTarget.textContent = owner
    this.toggle(this.choiceTarget, central)
    this.selectTarget.disabled = !central
    this.selectTarget.required = central

    const unallocated = central && this.selectTarget.value === "unallocated"
    this.toggle(this.reasonTarget, unallocated)
    this.reasonInputTarget.disabled = !unallocated
    this.reasonInputTarget.required = unallocated
  }

  hasWarehouse() {
    if (!this.hasWarehouseTarget) return false
    return this.warehouseTarget.value !== ""
  }

  currentOwner() {
    if (!this.hasWarehouseTarget) return ""
    const el = this.warehouseTarget
    if (el.tagName === "SELECT") {
      const option = el.options[el.selectedIndex]
      return (option && option.dataset.owner) || ""
    }
    return el.dataset.owner || ""
  }

  toggle(element, visible) { element.hidden = !visible }
}

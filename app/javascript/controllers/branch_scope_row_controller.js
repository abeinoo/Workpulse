import { Controller } from "@hotwired/stimulus"

// Role Edit: one permission's branch scope row (2026-12-06). Shows the hint of
// the chosen scope and reveals the branch multi-select only for Selected
// Branches, warning when that list is empty (= no branch access). Display
// only — the server validates the scope and the branches regardless.
export default class extends Controller {
  static targets = ["select", "hint", "list", "empty"]

  connect() {
    this.update()
  }

  update() {
    const scope = this.selectTarget.value
    this.hintTargets.forEach((hint) => { hint.hidden = hint.dataset.scope !== scope })

    const selected = scope === "selected_branches"
    if (this.hasListTarget) this.listTarget.hidden = !selected
    if (this.hasEmptyTarget) {
      const ticked = this.hasListTarget && this.listTarget.querySelector("input[type=checkbox]:checked")
      this.emptyTarget.hidden = !selected || Boolean(ticked)
    }
  }
}

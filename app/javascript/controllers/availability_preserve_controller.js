import { Controller } from "@hotwired/stimulus"

// The availability section is one Turbo Frame: every action re-renders it.
// What the user has typed in OTHER cards and not saved would be lost, so
// before the frame renders it is collected, and put back afterwards:
//   - settings fields (by data-preserve-id), only where the stored value is
//     still the one the user started from (never over someone else's change);
//   - an exclusion checkbox the user changed (the open "Exclude" / "Include
//     again" panel), re-opened only if the card's stored state is unchanged.
// Nothing is submitted: the panel just re-opens. The form that was submitted
// is skipped: its own result wins.
export default class extends Controller {
  connect() {
    this.beforeRender = this.#collect.bind(this)
    this.afterRender  = this.#restore.bind(this)
    this.submitStart  = (event) => { this.submitted = event.target }
    this.element.addEventListener("turbo:before-frame-render", this.beforeRender)
    this.element.addEventListener("turbo:frame-render", this.afterRender)
    this.element.addEventListener("turbo:submit-start", this.submitStart)
  }

  disconnect() {
    this.element.removeEventListener("turbo:before-frame-render", this.beforeRender)
    this.element.removeEventListener("turbo:frame-render", this.afterRender)
    this.element.removeEventListener("turbo:submit-start", this.submitStart)
  }

  #collect(event) {
    // Only the section frame itself (not a card's own lazy panel loading).
    if (event.target.id !== "product-availability") return

    this.fields = []
    this.element.querySelectorAll("input[data-preserve-id]").forEach((field) => {
      if (this.submitted && field.form === this.submitted) return
      const changed = field.type === "checkbox" ? field.checked !== field.defaultChecked : field.value !== field.defaultValue
      if (!changed) return
      this.fields.push({ id: field.dataset.preserveId, value: field.value, checked: field.checked,
                         stored: field.type === "checkbox" ? field.defaultChecked : field.defaultValue })
    })

    this.panels = []
    this.element.querySelectorAll("[data-availability-exclude-target='checkbox']").forEach((box) => {
      if (box.checked === box.defaultChecked) return
      const card = box.closest("[data-testid^='availability-card-']")
      // The checkbox's own form (product Edit page) or its panel's confirm form.
      const panelForm = card?.querySelector("[data-availability-exclude-target='panel'] form")
      if (this.submitted && (box.form === this.submitted || panelForm === this.submitted)) return
      this.panels.push({ card: card?.dataset.testid, stored: box.defaultChecked })
    })
  }

  #restore(event) {
    if (event.target.id !== "product-availability") return

    ;(this.fields || []).forEach((saved) => {
      const field = this.element.querySelector(`[data-preserve-id="${CSS.escape(saved.id)}"]`)
      if (!field) return
      const stored = field.type === "checkbox" ? field.defaultChecked : field.defaultValue
      if (stored !== saved.stored) return
      if (field.type === "checkbox") field.checked = saved.checked
      else field.value = saved.value
      field.dispatchEvent(new Event("input", { bubbles: true }))
      field.dispatchEvent(new Event("change", { bubbles: true }))
    })

    ;(this.panels || []).forEach((saved) => {
      const card = this.element.querySelector(`[data-testid="${CSS.escape(saved.card)}"]`)
      const box = card?.querySelector("[data-availability-exclude-target='checkbox']")
      if (!box || box.defaultChecked !== saved.stored) return
      box.checked = !saved.stored
      box.dispatchEvent(new Event("change", { bubbles: true })) // re-opens (and loads) the panel
    })

    this.fields = []
    this.panels = []
    this.submitted = null
  }
}

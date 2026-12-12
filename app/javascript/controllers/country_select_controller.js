import { Controller } from "@hotwired/stimulus"

// Sign-in country code picker: a native <select> (keyboard and screen-reader
// friendly, only the offered countries) laid over a compact flag + dialling
// code display. This keeps the display in step with the selection.
export default class extends Controller {
  static targets = ["select", "flag", "dial"]

  connect() { this.update() }

  update() {
    const option = this.selectTarget.selectedOptions[0]
    if (!option) return
    this.flagTarget.textContent = option.dataset.flag
    this.dialTarget.textContent = option.dataset.dial
  }
}

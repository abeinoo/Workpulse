import { Controller } from "@hotwired/stimulus"

// Copies the value of the `source` target to the clipboard and announces the
// result in the `status` target (a polite live region).
//
// With `auto` set, it also tries to copy as soon as the page shows the value
// (best effort: a browser may refuse a copy that no click started; then the
// Copy button stays the way, and nothing is announced).
export default class extends Controller {
  static targets = ["source", "status"]
  static values = { copied: String, failed: String, auto: Boolean }

  async connect() {
    if (!this.autoValue || !navigator.clipboard) return
    try {
      await navigator.clipboard.writeText(this.sourceTarget.value)
      this.announce(this.copiedValue)
    } catch {
      // Refused without a click: the Copy button remains.
    }
  }

  async copy() {
    const text = this.sourceTarget.value
    try {
      await navigator.clipboard.writeText(text)
      this.announce(this.copiedValue)
    } catch {
      this.sourceTarget.select()
      this.announce(this.failedValue)
    }
  }

  announce(message) {
    if (this.hasStatusTarget) this.statusTarget.textContent = message
  }
}

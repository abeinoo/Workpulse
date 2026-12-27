import { Controller } from "@hotwired/stimulus"

// Copies the value of the `source` target to the clipboard and announces the
// result in the `status` target (a polite live region).
export default class extends Controller {
  static targets = ["source", "status"]
  static values = { copied: String, failed: String }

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

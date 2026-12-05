import { Controller } from "@hotwired/stimulus"

// Location form: shows the "new warehouse name" field only while
// "Create a new warehouse" is the chosen associated-warehouse option.
// The server renders the same initial state, so the form works without JS.
export default class extends Controller {
  static targets = ["select", "newFields"]
  static values  = { newOption: String }

  connect() { this.toggle() }

  toggle() {
    const creating = this.selectTarget.value === this.newOptionValue
    this.newFieldsTarget.hidden = !creating
    this.newFieldsTarget.querySelectorAll("input").forEach((input) => { input.disabled = !creating })
  }
}

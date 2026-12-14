import { Controller } from "@hotwired/stimulus"

// Asks for confirmation before a form is submitted, for forms that bypass
// Turbo (data-turbo="false"), where data-turbo-confirm does not apply.
//
//   <form data-turbo="false" data-controller="submit-confirmation"
//         data-submit-confirmation-message-value="…" data-action="submit->submit-confirmation#confirm">
export default class extends Controller {
  static values = { message: String }

  confirm(event) {
    if (!window.confirm(this.messageValue)) event.preventDefault()
  }
}

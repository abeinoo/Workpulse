import { Controller } from "@hotwired/stimulus"

// Asks for confirmation before a form is submitted, for forms that bypass
// Turbo (data-turbo="false"), where data-turbo-confirm does not apply.
//
//   <form data-turbo="false" data-controller="confirm-submit"
//         data-confirm-submit-message-value="…" data-action="submit->confirm-submit#confirm">
export default class extends Controller {
  static values = { message: String }

  confirm(event) {
    if (!window.confirm(this.messageValue)) event.preventDefault()
  }
}

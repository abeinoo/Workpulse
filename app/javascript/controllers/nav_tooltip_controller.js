import { Controller } from "@hotwired/stimulus"

// Icon rail tooltips (layouts/_app_rail): shows the hovered or focused
// item's label next to it. One position: fixed element for the whole rail, so
// the rail's own overflow never clips it. Vertically centred on the item and
// placed just outside the rail's inline-end edge — right in LTR, left in RTL —
// measured with getBoundingClientRect, which is physical in both directions.
export default class extends Controller {
  static targets = ["tip"]

  connect() {
    this._hide = () => this.hide()
    window.addEventListener("scroll", this._hide, { passive: true })
    document.addEventListener("turbo:before-cache", this._hide)
  }

  disconnect() {
    window.removeEventListener("scroll", this._hide)
    document.removeEventListener("turbo:before-cache", this._hide)
  }

  show(event) {
    const item = event.currentTarget
    const label = item.dataset.tooltipLabel
    if (!label || !this.hasTipTarget) return

    const tip = this.tipTarget
    tip.textContent = label
    tip.hidden = false

    const rect = item.getBoundingClientRect()
    const rail = this.element.getBoundingClientRect()
    const rtl = document.documentElement.dir === "rtl"
    const gap = 8
    tip.style.top = `${Math.round(rect.top + rect.height / 2 - tip.offsetHeight / 2)}px`
    if (rtl) {
      tip.style.left = `${Math.round(rail.left - gap - tip.offsetWidth)}px`
    } else {
      tip.style.left = `${Math.round(rail.right + gap)}px`
    }
    tip.classList.toggle("app-rail__tooltip--rtl", rtl)
  }

  hide() {
    if (this.hasTipTarget) this.tipTarget.hidden = true
  }
}

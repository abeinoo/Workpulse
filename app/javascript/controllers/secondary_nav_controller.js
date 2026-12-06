import { Controller } from "@hotwired/stimulus"

// Collapse / expand the secondary navigation rail (layouts/_workspace, ≥1280px).
//
// The state is a class on <html> (`secondary-nav-collapsed`): <html> survives
// Turbo visits, and the bootstrap script in layouts/application applies the
// remembered state before first paint — so navigating or refreshing never
// animates or jumps. Only a user toggle animates (`secondary-nav-animating`
// for the length of the transition). Remembered in localStorage across pages,
// refreshes and sessions on this device.
const STORAGE_KEY = "secondaryNav"
const COLLAPSED = "secondary-nav-collapsed"
const ANIMATING = "secondary-nav-animating"

export default class extends Controller {
  static targets = ["rail", "toggle"]

  connect() {
    this._applyPageState()
    this.sync()
  }

  // A page may ask for the rail folded while it is shown
  // (data-secondary-nav-page="collapsed", e.g. Role Edit's two-panel editor,
  // 2026-12-06) without changing the remembered preference: every other
  // page shows the rail as the person left it, so the state is recomputed
  // from storage on each visit. A toggle on such a page still works as usual.
  _applyPageState() {
    let remembered = false
    try { remembered = localStorage.getItem(STORAGE_KEY) === "collapsed" } catch (e) { /* storage unavailable */ }
    const pageWantsCollapsed = document.querySelector("[data-secondary-nav-page='collapsed']") !== null
    document.documentElement.classList.toggle(COLLAPSED, remembered || pageWantsCollapsed)
  }

  disconnect() {
    clearTimeout(this._animationTimer)
  }

  toggle() {
    const root = document.documentElement
    const collapse = !root.classList.contains(COLLAPSED)

    root.classList.add(ANIMATING)
    root.classList.toggle(COLLAPSED, collapse)
    // The transition stays on until the rail's slide has really finished
    // (transitionend), with a timer as a fallback when no transition runs
    // (reduced motion, rail not displayed) or the event is missed.
    clearTimeout(this._animationTimer)
    const done = () => {
      clearTimeout(this._animationTimer)
      if (this.hasRailTarget) this.railTarget.removeEventListener("transitionend", onEnd)
      root.classList.remove(ANIMATING)
    }
    const onEnd = (event) => { if (event.target === this.railTarget && event.propertyName === "transform") done() }
    if (this.hasRailTarget) this.railTarget.addEventListener("transitionend", onEnd)
    this._animationTimer = setTimeout(done, 600)

    try {
      if (collapse) localStorage.setItem(STORAGE_KEY, "collapsed")
      else localStorage.removeItem(STORAGE_KEY)
    } catch (e) {
      /* storage unavailable: the state still applies to this page */
    }
    this.sync()
  }

  // aria-expanded, the button's label and the rail's `inert` follow the state.
  // `inert` keeps a hidden rail's links out of the tab order and away from
  // assistive technology; below 1280px the rail is not shown at all.
  sync() {
    const collapsed = document.documentElement.classList.contains(COLLAPSED)
    if (this.hasToggleTarget) {
      const button = this.toggleTarget
      const label = collapsed ? button.dataset.expandLabel : button.dataset.collapseLabel
      button.setAttribute("aria-expanded", collapsed ? "false" : "true")
      button.setAttribute("aria-label", label)
      button.setAttribute("title", label)
    }
    if (this.hasRailTarget) this.railTarget.inert = collapsed
  }
}

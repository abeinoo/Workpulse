import { Controller } from "@hotwired/stimulus"

// P6.3 (2026-11-29): the live summary of Role Edit's inventory permissions.
//
// It reads the form as it is now — each permission checkbox and, for a
// warehouse-scoped one, its scope chip's state (which
// inventory-scope-picker computes from the row's own fields) — and runs
// after every "inventory-scope-picker:refreshed", i.e. after any permission,
// dependency, section toggle or APPLIED picker change. Pending picker edits,
// a cancelled picker and the search box never refresh the form, so they never
// reach the summary. Each permission is counted on its own scope; nothing is
// merged. Display only: the server validates everything on save.
const SCOPE_WARNINGS = ["missing", "empty"] // the states the server refuses on save

export default class extends Controller {
  static targets = ["enabled", "scoped", "branch", "selected", "all", "businessWide", "warnings",
                    "noWarnings", "needsLine", "needsList", "sectionsLine", "sectionsList"]
  static values  = { labels: Object }

  connect() {
    this.refresh()
  }

  refresh() {
    const sections = this._sections()
    if (sections.length === 0) return

    const totals = { enabled: 0, total: 0, scoped: 0, businessWide: 0, branch: 0, selected: 0, all: 0 }
    const warnings = []
    const perSection = []

    sections.forEach(group => {
      const key   = group.dataset.group.replace(/^inventory_/, "")
      const boxes = [...group.querySelectorAll("input[type='checkbox'][data-perm]")]
      const held  = boxes.filter(box => box.checked)
      totals.total   += boxes.length
      totals.enabled += held.length
      perSection.push([group.dataset.group, key, held.length])

      held.forEach(box => {
        const card = box.closest(".permission-card")
        const chip = card?.querySelector("[data-role='scope-chip']")
        if (!chip) { totals.businessWide += 1; return }

        totals.scoped += 1
        const state = chip.dataset.state
        if (state === "branch") totals.branch += 1
        else if (state === "selected") totals.selected += 1
        else if (state === "all") { totals.selected += 1; totals.all += 1 }
        else if (SCOPE_WARNINGS.includes(state)) {
          const row = card.querySelector("[data-for-perm]")
          warnings.push({ perm: box.dataset.perm, name: row?.dataset.permissionName || box.dataset.perm, group: group.dataset.group })
        }
      })
    })

    this._stat(this.enabledTarget, "enabled", totals.enabled, totals.total)
    this._stat(this.scopedTarget, "scoped", totals.scoped)
    this._stat(this.branchTarget, "branch", totals.branch)
    this._statInto(this.selectedTarget, "selected", totals.selected)
    this._stat(this.allTarget, "all", totals.all, null, "(", ")")
    this._stat(this.businessWideTarget, "businessWide", totals.businessWide)

    const warningText = this.warningsTarget.querySelector("[data-role='text']")
    this.warningsTarget.dataset.count = warnings.length
    warningText.textContent = this._label("warnings", warnings.length)
    this.warningsTarget.hidden = warnings.length === 0
    this.element.classList.toggle("permission-live-summary--warn", warnings.length > 0)
    this.noWarningsTarget.hidden = warnings.length > 0 || totals.scoped === 0

    this.needsLineTarget.hidden = warnings.length === 0
    this._links(this.needsListTarget, warnings.map(w => ({ group: w.group, text: w.name, perm: w.perm })))

    const nonEmpty = perSection.filter(([, , count]) => count > 0)
    this.sectionsLineTarget.hidden = nonEmpty.length === 0
    this._links(this.sectionsListTarget, nonEmpty.map(([group, key, count]) => ({
      group, text: this.labelsValue.section_titles?.[key] || key, count, testid: `summary-section-${key}`
    })))

    // The folded tools line (2026-12-06) shows the same two facts.
    this.dispatch("updated", { detail: {
      enabledText: this.enabledTarget.textContent, warnings: warnings.length, warningText: warningText.textContent
    } })
  }

  // ── Helpers ───────────────────────────────────────────────────────────────

  _sections() {
    const form = this.element.closest("form") || document
    return [...form.querySelectorAll("[data-permission-role-form-target~='group'][data-group^='inventory_']")]
  }

  _label(key, count, total) {
    const labelKey = key === "businessWide" ? "business_wide" : key
    return (this.labelsValue[labelKey] || "").replace("__COUNT__", count).replace("__TOTAL__", total ?? "")
  }

  _stat(target, key, count, total = null, before = "", after = "") {
    target.dataset.count = count
    target.textContent = `${before}${this._label(key, count, total)}${after}`
  }

  // The Selected stat holds the "all grantable" aside: replace only its text.
  _statInto(target, key, count) {
    target.dataset.count = count
    const text = [...target.childNodes].find(node => node.nodeType === Node.TEXT_NODE)
    const label = `${this._label(key, count)} `
    if (text) text.textContent = label
    else target.prepend(document.createTextNode(label))
  }

  // Links into the existing section navigation (permission-role-form#jumpToSection).
  _links(holder, items) {
    holder.replaceChildren(...items.map(item => {
      const link = document.createElement("a")
      link.href = `#${item.group}`
      link.className = "permission-live-summary__link"
      link.dataset.section = item.group
      link.dataset.action = "click->permission-role-form#jumpToSection"
      if (item.perm) link.dataset.perm = item.perm
      if (item.testid) link.dataset.testid = item.testid
      const name = document.createElement("bdi")
      name.textContent = item.text
      link.append(name)
      if (item.count !== undefined) {
        const count = document.createElement("span")
        count.dir = "ltr"
        count.textContent = item.count
        link.append(" ", count)
      }
      return link
    }))
  }
}

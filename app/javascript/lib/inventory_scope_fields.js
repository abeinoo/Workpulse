// Role Edit — the warehouse scope fields of one inventory permission row, as
// the server reads them (unchanged contract): the scope <select>
// (permission_role[permission_scopes][perm]) and one hidden
// permission_role[warehouse_scopes][perm][] input per selected warehouse.
// Shared by inventory-scope-picker (one permission) and inventory-bulk-scope
// (several). The picker's option list is the one source of which warehouses
// may be offered for which permission (OrganizationAccess::RoleWarehouseScopes
// .options_for); nothing here widens it. The server validates everything again.

export const words = (text) => (text || "").split(" ").filter(Boolean)

export function scopeRows(root) {
  return [...root.querySelectorAll("[data-inventory-scope-picker-target~='row']")]
}

export function rowFor(root, perm) {
  return scopeRows(root).find(row => row.dataset.forPerm === perm)
}

export function scopeSelect(row) {
  return row.querySelector("select[data-role='scope-value']")
}

export function scopeIds(row) {
  return [...row.querySelectorAll("input[data-scope-id]")].map(input => input.value)
}

export function savedIds(row) {
  return words(row.dataset.savedIds)
}

// Replaces the row's carried warehouse ids (blank sentinel input untouched).
export function writeScopeIds(row, ids) {
  const holder = row.querySelector("[data-role='scope-ids']")
  holder.querySelectorAll("input[data-scope-id]").forEach(input => input.remove())
  ids.forEach(id => {
    const input = document.createElement("input")
    input.type  = "hidden"
    input.name  = `permission_role[warehouse_scopes][${row.dataset.forPerm}][]`
    input.value = id
    input.dataset.scopeId = id
    holder.appendChild(input)
  })
}

// Whether the select offers this scope value (Branch warehouse is disabled
// for a non-owner editor — the same rule the server enforces).
export function scopeAllowed(row, value) {
  return [...scopeSelect(row).options].some(option => option.value === value && !option.disabled)
}

export function pickerOptions(root) {
  return [...root.querySelectorAll("[data-inventory-scope-picker-target~='option']")]
}

// The warehouses offered for perm, in list order (name order).
export function offeredOptions(root, perm) {
  return pickerOptions(root).filter(option => words(option.dataset.grantableFor).includes(perm))
}

export const isActive = (option) => option.dataset.active === "true"

export function warehouseName(root, id) {
  const option = pickerOptions(root).find(o => o.dataset.id === String(id))
  return option?.querySelector("input")?.dataset.name || `#${id}`
}

export function grantCheckbox(root, perm) {
  return root.querySelector(`input[type='checkbox'][data-permission-role-form-target~='checkbox'][data-perm='${perm}']`)
}

export function isGranted(root, perm) {
  return Boolean(grantCheckbox(root, perm)?.checked)
}

// Whether the row's scope is optional (PermissionRole::OPTIONAL_WAREHOUSE_SCOPE_PERMISSIONS):
// no scope is a valid choice there, never a save blocker.
export const scopeOptional = (row) => row.dataset.scopeOptional === "true"

// The chip state of a row (same states as PermissionRolesHelper#inventory_scope_summary).
// "unscoped": an optional scope left unset (not a warning).
export function scopeState(root, row) {
  if (!isGranted(root, row.dataset.forPerm)) return "not_granted"
  const kind = scopeSelect(row).value
  if (!kind) return scopeOptional(row) ? "unscoped" : "missing"
  if (kind === "branch_warehouse") return "branch"
  const ids = new Set(scopeIds(row))
  if (ids.size === 0) return "empty"
  const listable = offeredOptions(root, row.dataset.forPerm).filter(isActive)
  if (listable.length > 0 && listable.every(o => ids.has(o.dataset.id))) return "all"
  return "selected"
}

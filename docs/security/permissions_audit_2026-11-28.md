# WorkPulse permissions audit — Step 1 (2026-11-28)

Status: **audit only. No code changed for this audit.** The working tree still
holds the uncommitted inventory warehouse-scope work on
`feature/inventory-access-scopes`.

Verification levels used below:
- **Verified**: the enforcement path was read end to end and a spec exercises it.
- **Code-traced**: the path was read end to end; no test proves it yet.
- **Referenced**: the permission appears in enforcement code. The full path
  (all entry points, exports, API, views) has **not** been traced yet.

Only the findings in section 2 are code-traced. Every other row of the matrix
is "Referenced". It is a map for the module-by-module work in Step 4, not a
claim that those permissions work.

## 1. Catalogue facts

- 156 permissions in 30 groups (`PermissionRole::PERMISSION_GROUPS`).
- Dependencies: `PERMISSION_DEPENDENCIES`. `GRANDFATHERED_DEPENDENCIES` only
  relaxes validation for roles saved before a dependency existed. It grants
  nothing.
- `User#can?` = owner → true; otherwise `permission_role.permissions.include?`.
  It is read live per request with no cache, so revocation takes effect on the
  next request (code-traced).
- 33 inventory permissions need an explicit warehouse scope (Branch Warehouse or
  Selected Warehouses). Branch and employee data scopes: `SCOPABLE_PERMISSIONS`
  through BranchScope / EmployeeScope.
- 136 of 156 permissions have a UI description
  (`admin.permission_roles.permission_descriptions`).
- No controller uses Pundit's `verify_authorized` / `verify_policy_scoped`
  safety net (F7).

## 2. Findings (code-traced)

### F1 — CRITICAL: `view_inventory_reports` is not enforced (your reported bug)
Root cause: every gate is an OR that also admits the broader permissions.
- `Inventory::ReportsController#require_reports_access!` (`app/controllers/inventory/reports_controller.rb:253`):
  `view_inventory_reports || view_inventory || manage_inventory`.
- The same rule gates the Inventory Overview dashboard (`inventory_root_path`,
  `Inventory::DashboardController`, built entirely from `Inventory::Reports::*`)
  and the sidebar links (`WorkspaceHelper#inventory_workspace_config`, `reports_access`).
- Endpoints affected, all of them, including direct URL and forged requests:
  `/inventory/reports`, `current_stock`, `movements`,
  **`movements/export` (CSV/XLSX)**, `supplier_purchases`, `low_stock`,
  `no_movement`, `branch_comparison`, **`branch_comparison/export` (CSV/XLSX)**,
  `consumption`, `transfers`, `adjustments`, `purchases`, and `/inventory` (Overview).
- So unchecking `view_inventory_reports` changes nothing for anyone who holds
  `view_inventory` or `manage_inventory`. Because `manage_inventory` depends on
  `view_inventory`, the permission is decisive only for a role that holds it
  *without* `view_inventory`.
- Pre-existing: identical on `main`. Not introduced by the warehouse-scope branch.
- Related, needs a decision: the home dashboard's inventory alert section
  (`DashboardController#show_inventory_section?`) uses `view_inventory`. It shows
  low-stock alerts, not reports.

### F2 — HIGH: API attendance summary is gated by an unrelated permission
- `GET /api/v1/reports/attendance/summary` uses `require_manager!` =
  `manage_employees || view_employees` (`app/controllers/api/v1/base_controller.rb:32`).
- It returns per-employee present, late, absent, early-leave and overtime days
  and minutes (`Reports::AttendanceSummary`).
- A user with `view_employees` and without `view_attendance` gets attendance
  data. Branch scoping applies. No web screen uses this service. No spec covers
  this endpoint.
- **Status (2026-12-10):** registered as BUG-083; fix gates the report on
  `view_attendance` via `AttendanceRecordPolicy#summary_report?` (branch
  `fix/api-attendance-report-view-attendance`, not merged).

### F3 — `export_reports` is enforced nowhere
- No export endpoint checks it: 27 `send_data` calls in 18 controllers (inventory, finance,
  payroll, performance, laundry, employees, attendance, API payroll CSV).
- Each export is gated only by its screen's view permission.
- It appears only in the catalogue and in default role archetypes, so the
  checkbox has no effect. Needs a business decision:
  - (a) enforce it on every report export, which removes exports from roles
    that have views without it; or
  - (b) retire it with a documented reason (rename/removal needs your approval).

### F4 — `manage_stock_receipts` is enforced nowhere
- It sits in the inventory group (depends on `view_inventory`) but nothing reads
  it. It looks superseded by create/approve/confirm/void_goods_receipts.
- Not removed: business purpose to be confirmed.
- It is also warehouse-scopable today, so a role must pick a scope for a
  permission that does nothing.

### F5 — `manage_inventory` is an umbrella
- It admits every inventory operation: receipts, issues, adjustments, counts,
  purchase requests, warehouses, products, suppliers. Plus all reports, per F1.
- This is by design (each operation list in `Inventory::WarehousePermissions`
  includes it), but nothing in the Role Edit UI says so.
- It needs a description and a broad-access warning, or a decision to narrow it.

### F6 — `view_dashboard` gates only one block
- `DashboardController#business_analytics?` requires
  `view_dashboard && business_wide_attendance?`. The rest of the home dashboard
  is gated per section by other permissions.
- The label suggests it controls the dashboard. Needs a clearer description,
  not a code change.

### F7 — No authorization safety net
- No `after_action :verify_authorized` anywhere. A new action that forgets
  `authorize` is silently open.
- Today every non-API web controller has at least one check. Exceptions are
  self-only: locale, preferences, password, birthday, Devise.
- Three API controllers (`attendance`, `punches`, `biometric_base`) have no
  Pundit call: they are self-service or device-token based, to be traced in Step 4.

### F8 — Authorization patterns are inconsistent
- Gates are written four ways: Pundit policies, controller
  `require_*_access!` before_actions, raw `can?` in views/helpers (sidebar,
  workspace nav), and API `require_manager!`.
- 141 OR-combined permission gates exist. Most are a legitimate "view OR
  manage" pair. The risky ones are cross-module ORs, listed for review in
  Step 4:
  - `DepartmentPolicy`, `EvaluationTemplatePolicy`, `EvaluationCriterionPolicy`:
    `manage_settings` grants performance-template management.
  - `CustodyAccountPolicy#index?`: `view_expenses`/`create_expenses` open the
    Employee Balances page (scope then limits rows).
  - `PaymentMethodPolicy#index?`: `view_finance_dashboard`.
  - `TillRefundPolicy#index?` and `RemainingDepositBalancePolicy#index?`:
    `view_daily_reconciliation`.
  - `BankDisputePolicy#create?`: `create_till_deposit` for one's own shift
    (documented and intended).
- Nav visibility is computed separately from the controller gates (e.g.
  `reports_access` in WorkspaceHelper duplicates `require_reports_access!`), so
  the two can drift.

### F9 — Six permissions no spec mentions
`view_stock_count_reports`, `view_performance_reports`, `adjust_till_handover`,
`view_own_employee_reconciliation_summary`, `correct_opening_float`,
`approve_balance_requests`. Their enforcement is unproven.

## 3. Proposed fix for F1 (needs your decision before I implement)
1. First add a regression spec that reproduces the bug. A user with
   `view_inventory` (+ `manage_inventory`) and without `view_inventory_reports`:
   - is refused every reports action and both exports (direct GET, CSV and XLSX);
   - does not see the nav links.
2. Make `Inventory::ReportsController` require **`view_inventory_reports` only**:
   - no `view_inventory`, no `manage_inventory`, owners unchanged;
   - one predicate (e.g. `InventoryReportPolicy#access?`) used by the controller
     *and* the nav, so they cannot drift.
3. Warehouse scope for reports = `view_inventory_reports`'s own scope only. This
   removes the `WarehousePermissions.reports(user)` fallback to the view scope
   that I added in the scope work.
4. Decision **D-A**: should the Inventory Overview dashboard (`/inventory`) also
   require `view_inventory_reports`? It shows stock value, movement totals,
   low-stock and active-product figures. Or should it stay with `view_inventory`?
5. Deploy impact: roles that hold `view_inventory` but not
   `view_inventory_reports` lose reports, which is the intended effect. Data is
   not modified; owners re-check the permission where wanted.

## 4. Role Edit redesign proposal (Step 3)
What exists now:
- groups as `<details>`, all rendered open (hence the length);
- search, group toggle, select all, presets;
- descriptions for 136/156 permissions;
- warehouse-scope rows.

Proposal, reusing the existing design system and the Stimulus controller:
- **Two-pane layout**: a category rail (≈10 modules built from the 30 groups,
  each with a count and a partial-state indicator) plus the selected
  category's permissions. On mobile, an accordion. RTL mirrors the panes.
- Modules: Organization & Access; Employees & HR (employees, onboarding,
  insurance); Attendance & Shifts; Payroll & Adjustments; Requests; Finance
  (overview, expenses, expense admin, employee balances, expense reports,
  obligations); Daily Reconciliation & Sales (DR, POS import, deposit
  verification); Inventory (inventory, issues, transfers + warehouse scopes);
  Performance; Laundry; Reports & Dashboard; Settings.
- Each permission row shows: name, description (fill the missing 20), key on
  hover, scope control inline, and "requires X" / "required by Y" badges. A
  dependent permission cannot be checked until its requirement is; unchecking
  a requirement lists what it will remove.
- **Sticky summary bar**: selected count, broad-access flags (`manage_inventory`,
  `manage_roles`, `manage_settings`, business-wide scopes, Selected Warehouses
  lists), and a **Review** step before Save. The review lists, per module, what
  the role can do and which warehouses or branches.
- No authorization logic in the UI. It mirrors the catalogue; the server
  validation remains the authority.

## 5. Test strategy (Steps 2, 4, 5)
- **Per-permission request matrix**, generated from the catalogue. For every
  permission and protected endpoint: holder → allowed; same role minus the
  permission → refused (direct GET/POST, forged params, export formats, API
  JSON); other business → 404/refused; out-of-scope branch/warehouse → refused.
- **Catalogue guard spec**: every permission must be referenced by a policy,
  controller or service (fails on new dead permissions); every export action
  must be listed with its gate; no cross-module OR without an allowlist entry.
- **Nav/controller agreement**: each workspace link's predicate equals its
  controller gate.
- **Revocation**: grant → access; remove the permission from the role → the
  next request is refused.
- Existing workflow specs stay as the regression net. Full suite at the end,
  with approval.

## 6. Implementation plan
1. F1: reproduce, fix, single shared predicate, scope cleanup (after D-A).
2. F2: gate the API attendance summary by `view_attendance` (its own scope), with a spec.
3. Decisions F3/F4 (export_reports, manage_stock_receipts), then implement the decision.
4. Role Edit redesign (UI only), EN/AR, system specs.
5. Module-by-module trace of the "Referenced" rows (inventory → finance/DR →
   payroll → HR/attendance → performance → laundry → admin), with matrix
   specs, cross-module OR review (F8) and a `verify_authorized` rollout (F7).
6. Focused, architecture, security, then browser specs; full suite when you approve.

## 7. Coverage matrix
Counts = number of files in that layer that mention the permission key
(mechanical census, not proof of enforcement). Nav/JS = helpers + JavaScript.

| # | Permission | Group | Deps | WH scope | Pol | Ctl | API | Svc | Views | Nav/JS | Specs | Status |
|---|---|---|---|---|---|---|---|---|---|---|---|---|
| 1 | `view_employees` | employees |  |  | 4 | 11 | 2 | 1 | 3 | 0 | 84 | Over-broad on API — admits the attendance summary report (F2) |
| 2 | `manage_employees` | employees | view_employees |  | 2 | 1 | 1 | 1 | 4 | 0 | 29 | Over-broad on API — admits the attendance summary report (F2) |
| 3 | `manage_salary_profiles` | employees | view_employees |  | 1 | 2 | 0 | 0 | 0 | 0 | 8 | Referenced in enforcement code — path not yet traced (unverified) |
| 4 | `view_salary_history` | employees | view_payroll |  | 1 | 0 | 0 | 2 | 1 | 0 | 3 | Referenced in enforcement code — path not yet traced (unverified) |
| 5 | `view_salary_payment_holds` | employees | view_payroll |  | 1 | 0 | 0 | 0 | 0 | 0 | 4 | Referenced in enforcement code — path not yet traced (unverified) |
| 6 | `manage_salary_payment_holds` | employees | view_salary_payment_holds |  | 1 | 0 | 0 | 0 | 0 | 0 | 4 | Referenced in enforcement code — path not yet traced (unverified) |
| 7 | `export_employees` | employees | view_employees |  | 1 | 0 | 0 | 2 | 1 | 0 | 4 | Referenced in enforcement code — path not yet traced (unverified) |
| 8 | `export_employee_identity` | employees | export_employees |  | 1 | 0 | 0 | 1 | 0 | 0 | 3 | Referenced in enforcement code — path not yet traced (unverified) |
| 9 | `create_employee_requests` | employee_onboarding | view_employee_requests |  | 1 | 0 | 0 | 0 | 0 | 0 | 4 | Referenced in enforcement code — path not yet traced (unverified) |
| 10 | `view_employee_requests` | employee_onboarding |  |  | 1 | 0 | 0 | 0 | 0 | 0 | 3 | Referenced in enforcement code — path not yet traced (unverified) |
| 11 | `view_all_employee_requests` | employee_onboarding | view_employee_requests |  | 1 | 0 | 0 | 0 | 0 | 0 | 4 | Referenced in enforcement code — path not yet traced (unverified) |
| 12 | `review_employee_requests` | employee_onboarding | view_all_employee_requests |  | 1 | 0 | 0 | 0 | 0 | 0 | 3 | Referenced in enforcement code — path not yet traced (unverified) |
| 13 | `approve_employee_requests` | employee_onboarding | view_all_employee_requests |  | 1 | 0 | 0 | 0 | 0 | 0 | 3 | Referenced in enforcement code — path not yet traced (unverified) |
| 14 | `reject_employee_requests` | employee_onboarding | view_all_employee_requests |  | 1 | 0 | 0 | 0 | 0 | 0 | 3 | Referenced in enforcement code — path not yet traced (unverified) |
| 15 | `request_employee_changes` | employee_onboarding | view_all_employee_requests |  | 1 | 0 | 0 | 0 | 0 | 0 | 3 | Referenced in enforcement code — path not yet traced (unverified) |
| 16 | `view_employee_insurance` | insurance |  |  | 1 | 0 | 0 | 1 | 0 | 0 | 6 | Referenced in enforcement code — path not yet traced (unverified) |
| 17 | `manage_employee_insurance` | insurance | view_employee_insurance |  | 1 | 0 | 0 | 1 | 1 | 0 | 5 | Referenced in enforcement code — path not yet traced (unverified) |
| 18 | `view_attendance` | attendance |  |  | 2 | 5 | 1 | 0 | 4 | 2 | 36 | **BYPASSED on API** — /api/v1/reports/attendance admits view_employees alone (F2) |
| 19 | `manage_attendance` | attendance | view_attendance |  | 2 | 3 | 0 | 2 | 0 | 1 | 9 | Referenced in enforcement code — path not yet traced (unverified) |
| 20 | `delete_attendance` | attendance | manage_attendance |  | 1 | 0 | 0 | 1 | 0 | 0 | 3 | Referenced in enforcement code — path not yet traced (unverified) |
| 21 | `manage_devices` | attendance |  |  | 2 | 2 | 0 | 0 | 2 | 1 | 8 | Referenced in enforcement code — path not yet traced (unverified) |
| 22 | `view_payroll` | payroll |  |  | 9 | 13 | 3 | 5 | 9 | 0 | 69 | Referenced in enforcement code — path not yet traced (unverified) |
| 23 | `view_draft_payroll` | payroll | view_payroll |  | 1 | 0 | 0 | 0 | 0 | 0 | 6 | Referenced in enforcement code — path not yet traced (unverified) |
| 24 | `view_payroll_analytics` | payroll | view_payroll |  | 1 | 1 | 2 | 0 | 1 | 0 | 6 | Referenced in enforcement code — path not yet traced (unverified) |
| 25 | `view_payroll_audit_log` | payroll | view_payroll |  | 1 | 1 | 0 | 0 | 1 | 0 | 3 | Referenced in enforcement code — path not yet traced (unverified) |
| 26 | `create_payroll` | payroll | view_payroll |  | 1 | 0 | 0 | 0 | 0 | 0 | 3 | Referenced in enforcement code — path not yet traced (unverified) |
| 27 | `regenerate_payroll` | payroll | view_payroll |  | 2 | 0 | 0 | 0 | 1 | 0 | 5 | Referenced in enforcement code — path not yet traced (unverified) |
| 28 | `submit_payroll_review` | payroll | view_payroll |  | 1 | 0 | 0 | 0 | 0 | 0 | 9 | Referenced in enforcement code — path not yet traced (unverified) |
| 29 | `complete_branch_review` | payroll | view_payroll |  | 2 | 1 | 1 | 2 | 1 | 0 | 14 | Referenced in enforcement code — path not yet traced (unverified) |
| 30 | `approve_payroll_items` | payroll | view_payroll |  | 1 | 0 | 0 | 0 | 0 | 0 | 5 | Referenced in enforcement code — path not yet traced (unverified) |
| 31 | `manage_payroll_overrides` | payroll | view_payroll |  | 2 | 0 | 0 | 2 | 1 | 0 | 2 | Referenced in enforcement code — path not yet traced (unverified) |
| 32 | `manage_payroll_deduction_waivers` | payroll | view_payroll |  | 2 | 0 | 0 | 2 | 1 | 0 | 3 | Referenced in enforcement code — path not yet traced (unverified) |
| 33 | `manage_payroll_addition_cancellations` | payroll | view_payroll |  | 1 | 0 | 0 | 1 | 1 | 0 | 2 | Referenced in enforcement code — path not yet traced (unverified) |
| 34 | `finalize_payroll` | payroll | view_payroll |  | 1 | 1 | 0 | 0 | 1 | 0 | 7 | Referenced in enforcement code — path not yet traced (unverified) |
| 35 | `pay_payroll` | payroll | view_payroll |  | 2 | 1 | 0 | 0 | 1 | 0 | 3 | Referenced in enforcement code — path not yet traced (unverified) |
| 36 | `reopen_payroll` | payroll | view_payroll |  | 1 | 0 | 0 | 0 | 1 | 0 | 2 | Referenced in enforcement code — path not yet traced (unverified) |
| 37 | `delete_payroll` | payroll | view_payroll |  | 1 | 0 | 0 | 0 | 0 | 0 | 2 | Referenced in enforcement code — path not yet traced (unverified) |
| 38 | `pay_advances` | payroll | view_requests |  | 1 | 0 | 0 | 0 | 1 | 0 | 5 | Referenced in enforcement code — path not yet traced (unverified) |
| 39 | `view_adjustments` | adjustments |  |  | 1 | 2 | 0 | 0 | 2 | 0 | 8 | Referenced in enforcement code — path not yet traced (unverified) |
| 40 | `manage_adjustments` | adjustments | view_adjustments |  | 1 | 2 | 0 | 0 | 5 | 0 | 6 | Referenced in enforcement code — path not yet traced (unverified) |
| 41 | `approve_adjustments` | adjustments | view_adjustments |  | 2 | 2 | 0 | 5 | 3 | 0 | 13 | Referenced in enforcement code — path not yet traced (unverified) |
| 42 | `edit_approved_adjustments` | adjustments | manage_adjustments |  | 1 | 0 | 0 | 1 | 0 | 0 | 2 | Referenced in enforcement code — path not yet traced (unverified) |
| 43 | `view_requests` | requests |  |  | 1 | 1 | 0 | 0 | 3 | 0 | 29 | Referenced in enforcement code — path not yet traced (unverified) |
| 44 | `approve_requests` | requests | view_requests |  | 1 | 1 | 0 | 0 | 5 | 0 | 25 | Referenced in enforcement code — path not yet traced (unverified) |
| 45 | `view_shifts` | shifts |  |  | 3 | 2 | 0 | 0 | 0 | 0 | 22 | Referenced in enforcement code — path not yet traced (unverified) |
| 46 | `manage_shifts` | shifts |  |  | 3 | 3 | 0 | 1 | 1 | 1 | 7 | Referenced in enforcement code — path not yet traced (unverified) |
| 47 | `assign_shifts` | shifts | view_shifts |  | 4 | 2 | 0 | 0 | 1 | 1 | 12 | Referenced in enforcement code — path not yet traced (unverified) |
| 48 | `manage_holidays` | shifts |  |  | 1 | 0 | 0 | 0 | 0 | 1 | 2 | Referenced in enforcement code — path not yet traced (unverified) |
| 49 | `view_dashboard` | reports |  |  | 0 | 1 | 0 | 0 | 0 | 0 | 5 | Partial — gates only the business-wide analytics block of the home dashboard (F6) |
| 50 | `view_reports` | reports |  |  | 1 | 0 | 0 | 0 | 3 | 0 | 2 | Referenced in enforcement code — path not yet traced (unverified) |
| 51 | `export_reports` | reports |  |  | 0 | 0 | 0 | 0 | 0 | 0 | 1 | **DEAD** — checked nowhere; exports use their screen permission (F3) |
| 52 | `view_inventory` | inventory |  | yes | 11 | 4 | 0 | 3 | 0 | 1 | 157 | Enforced, but also opens all inventory reports and the Overview (F1) |
| 53 | `manage_inventory` | inventory | view_inventory | yes | 12 | 5 | 0 | 5 | 13 | 1 | 49 | Umbrella — admits every inventory operation and all inventory reports (F5) |
| 54 | `view_inventory_reports` | inventory |  | yes | 0 | 2 | 0 | 1 | 0 | 1 | 12 | **NOT ENFORCED** — every gate also admits view_inventory / manage_inventory (F1) |
| 55 | `manage_suppliers` | inventory | view_inventory |  | 1 | 0 | 0 | 0 | 2 | 0 | 3 | Referenced in enforcement code — path not yet traced (unverified) |
| 56 | `manage_products` | inventory | view_inventory |  | 4 | 0 | 0 | 1 | 4 | 0 | 13 | Referenced in enforcement code — path not yet traced (unverified) |
| 57 | `manage_product_availability` | inventory | view_inventory | yes | 1 | 2 | 0 | 2 | 0 | 0 | 9 | Referenced in enforcement code — path not yet traced (unverified) |
| 58 | `manage_stock_receipts` | inventory | view_inventory | yes | 0 | 0 | 0 | 0 | 0 | 0 | 1 | **DEAD** — checked nowhere (F4) |
| 59 | `create_goods_receipts` | inventory | view_inventory | yes | 2 | 1 | 0 | 1 | 1 | 0 | 16 | Referenced in enforcement code — path not yet traced (unverified) |
| 60 | `approve_goods_receipts` | inventory | view_inventory | yes | 1 | 0 | 0 | 1 | 0 | 0 | 27 | Referenced in enforcement code — path not yet traced (unverified) |
| 61 | `confirm_goods_receipts` | inventory | view_inventory | yes | 1 | 0 | 0 | 1 | 0 | 0 | 17 | Referenced in enforcement code — path not yet traced (unverified) |
| 62 | `void_goods_receipts` | inventory | view_inventory | yes | 1 | 0 | 0 | 1 | 0 | 0 | 12 | Referenced in enforcement code — path not yet traced (unverified) |
| 63 | `manage_stock_transfers` | inventory | view_inventory | yes | 1 | 0 | 0 | 1 | 0 | 0 | 7 | Referenced in enforcement code — path not yet traced (unverified) |
| 64 | `manage_stock_counts` | inventory | view_inventory | yes | 1 | 0 | 0 | 1 | 1 | 0 | 17 | Referenced in enforcement code — path not yet traced (unverified) |
| 65 | `post_stock_counts` | inventory | view_inventory | yes | 1 | 0 | 0 | 1 | 0 | 0 | 14 | Referenced in enforcement code — path not yet traced (unverified) |
| 66 | `view_stock_count_reports` | inventory |  | yes | 1 | 0 | 0 | 1 | 0 | 0 | 0 | Enforced (StockCountPolicy#index?, own warehouse scope) — no spec names it |
| 67 | `create_purchase_requests` | inventory | view_inventory | yes | 1 | 0 | 0 | 3 | 2 | 0 | 19 | Referenced in enforcement code — path not yet traced (unverified) |
| 68 | `approve_purchase_requests` | inventory | view_inventory | yes | 1 | 0 | 0 | 1 | 0 | 0 | 15 | Referenced in enforcement code — path not yet traced (unverified) |
| 69 | `manage_purchase_request_advances` | inventory | view_inventory | yes | 1 | 0 | 0 | 1 | 0 | 0 | 9 | Referenced in enforcement code — path not yet traced (unverified) |
| 70 | `confirm_purchase_request_advances` | inventory | view_inventory | yes | 1 | 0 | 0 | 1 | 0 | 0 | 7 | Referenced in enforcement code — path not yet traced (unverified) |
| 71 | `view_stock_issues` | stock_issues |  | yes | 0 | 5 | 0 | 1 | 0 | 1 | 14 | Referenced in enforcement code — path not yet traced (unverified) |
| 72 | `create_stock_issues` | stock_issues | view_stock_issues | yes | 1 | 1 | 0 | 7 | 0 | 0 | 21 | Referenced in enforcement code — path not yet traced (unverified) |
| 73 | `approve_stock_issues` | stock_issues | view_stock_issues | yes | 0 | 0 | 0 | 2 | 0 | 0 | 19 | Referenced in enforcement code — path not yet traced (unverified) |
| 74 | `confirm_stock_issues` | stock_issues | view_stock_issues | yes | 0 | 0 | 0 | 2 | 0 | 0 | 15 | Referenced in enforcement code — path not yet traced (unverified) |
| 75 | `cancel_stock_issues` | stock_issues | view_stock_issues | yes | 1 | 0 | 0 | 2 | 0 | 0 | 7 | Referenced in enforcement code — path not yet traced (unverified) |
| 76 | `void_stock_issues` | stock_issues | view_stock_issues | yes | 1 | 0 | 0 | 2 | 0 | 0 | 8 | Referenced in enforcement code — path not yet traced (unverified) |
| 77 | `quick_issue_stock` | stock_issues |  | yes | 1 | 2 | 0 | 3 | 0 | 0 | 4 | Referenced in enforcement code — path not yet traced (unverified) |
| 78 | `manage_stock_issues` | stock_issues | view_inventory |  | 0 | 0 | 0 | 1 | 0 | 0 | 3 | Legacy by design — grants nothing (documented in code) |
| 79 | `view_stock_transfers` | stock_transfers |  | yes | 0 | 0 | 0 | 1 | 0 | 0 | 11 | Referenced in enforcement code — path not yet traced (unverified) |
| 80 | `create_stock_transfers` | stock_transfers | view_stock_transfers | yes | 0 | 0 | 0 | 3 | 0 | 0 | 11 | Referenced in enforcement code — path not yet traced (unverified) |
| 81 | `approve_stock_transfers` | stock_transfers | view_stock_transfers | yes | 1 | 2 | 0 | 3 | 0 | 0 | 11 | Referenced in enforcement code — path not yet traced (unverified) |
| 82 | `edit_pending_stock_transfers` | stock_transfers | view_stock_transfers | yes | 0 | 0 | 0 | 2 | 0 | 0 | 9 | Referenced in enforcement code — path not yet traced (unverified) |
| 83 | `reject_stock_transfers` | stock_transfers | view_stock_transfers | yes | 0 | 0 | 0 | 2 | 0 | 0 | 9 | Referenced in enforcement code — path not yet traced (unverified) |
| 84 | `cancel_stock_transfers` | stock_transfers | view_stock_transfers | yes | 0 | 0 | 0 | 2 | 0 | 0 | 9 | Referenced in enforcement code — path not yet traced (unverified) |
| 85 | `dispatch_stock_transfers` | stock_transfers | view_stock_transfers | yes | 0 | 0 | 0 | 3 | 0 | 0 | 8 | Referenced in enforcement code — path not yet traced (unverified) |
| 86 | `receive_stock_transfers` | stock_transfers | view_stock_transfers | yes | 0 | 0 | 0 | 3 | 0 | 0 | 7 | Referenced in enforcement code — path not yet traced (unverified) |
| 87 | `resolve_stock_transfer_discrepancies` | stock_transfers | view_stock_transfers | yes | 0 | 0 | 0 | 3 | 0 | 0 | 5 | Referenced in enforcement code — path not yet traced (unverified) |
| 88 | `view_performance_dashboard` | performance |  |  | 0 | 2 | 0 | 0 | 0 | 1 | 6 | Referenced in enforcement code — path not yet traced (unverified) |
| 89 | `view_notes` | performance |  |  | 1 | 1 | 0 | 0 | 0 | 1 | 2 | Referenced in enforcement code — path not yet traced (unverified) |
| 90 | `view_monthly_reviews` | performance |  |  | 1 | 2 | 0 | 0 | 2 | 1 | 5 | Referenced in enforcement code — path not yet traced (unverified) |
| 91 | `view_performance_reports` | performance |  |  | 0 | 2 | 0 | 0 | 0 | 1 | 0 | Referenced in enforcement code — **no spec names it**; path not traced |
| 92 | `manage_evaluation_templates` | performance | view_performance_dashboard |  | 4 | 2 | 0 | 0 | 1 | 1 | 5 | Referenced in enforcement code — path not yet traced (unverified) |
| 93 | `create_observations` | performance | view_notes |  | 1 | 1 | 0 | 0 | 1 | 1 | 2 | Referenced in enforcement code — path not yet traced (unverified) |
| 94 | `manage_reviews` | performance | view_monthly_reviews |  | 1 | 2 | 0 | 0 | 2 | 1 | 4 | Referenced in enforcement code — path not yet traced (unverified) |
| 95 | `finalize_reviews` | performance | view_monthly_reviews, manage_reviews |  | 1 | 2 | 0 | 0 | 0 | 1 | 1 | Referenced in enforcement code — path not yet traced (unverified) |
| 96 | `create_till_session` | daily_reconciliation |  |  | 2 | 1 | 0 | 0 | 1 | 0 | 6 | Referenced in enforcement code — path not yet traced (unverified) |
| 97 | `view_daily_reconciliation` | daily_reconciliation |  |  | 8 | 4 | 0 | 0 | 0 | 0 | 67 | Referenced in enforcement code — path not yet traced (unverified) |
| 98 | `view_session_totals` | daily_reconciliation | view_daily_reconciliation |  | 1 | 2 | 0 | 0 | 4 | 0 | 10 | Referenced in enforcement code — path not yet traced (unverified) |
| 99 | `view_reconciliation_workflow` | daily_reconciliation | view_daily_reconciliation |  | 1 | 1 | 0 | 0 | 1 | 0 | 3 | Referenced in enforcement code — path not yet traced (unverified) |
| 100 | `view_reconciliation_insights` | daily_reconciliation | view_daily_reconciliation |  | 1 | 1 | 0 | 0 | 1 | 0 | 3 | Referenced in enforcement code — path not yet traced (unverified) |
| 101 | `close_till_session` | daily_reconciliation |  |  | 3 | 1 | 0 | 0 | 1 | 0 | 37 | Referenced in enforcement code — path not yet traced (unverified) |
| 102 | `accept_till_handover` | daily_reconciliation |  |  | 2 | 2 | 0 | 1 | 0 | 0 | 11 | Referenced in enforcement code — path not yet traced (unverified) |
| 103 | `create_till_deposit` | daily_reconciliation | close_till_session |  | 4 | 1 | 0 | 1 | 0 | 0 | 24 | Referenced in enforcement code — path not yet traced (unverified) |
| 104 | `verify_daily_reconciliation` | daily_reconciliation | view_daily_reconciliation |  | 1 | 1 | 0 | 0 | 0 | 0 | 10 | Referenced in enforcement code — path not yet traced (unverified) |
| 105 | `edit_session_totals` | daily_reconciliation | view_daily_reconciliation |  | 1 | 2 | 0 | 1 | 1 | 0 | 2 | Referenced in enforcement code — path not yet traced (unverified) |
| 106 | `edit_day_close_amounts` | daily_reconciliation | view_daily_reconciliation |  | 1 | 1 | 0 | 1 | 1 | 0 | 3 | Referenced in enforcement code — path not yet traced (unverified) |
| 107 | `void_till_handover` | daily_reconciliation | view_daily_reconciliation |  | 1 | 1 | 0 | 0 | 0 | 0 | 1 | Referenced in enforcement code — path not yet traced (unverified) |
| 108 | `reverse_till_handover` | daily_reconciliation | view_daily_reconciliation |  | 1 | 0 | 0 | 0 | 0 | 0 | 1 | Referenced in enforcement code — path not yet traced (unverified) |
| 109 | `adjust_till_handover` | daily_reconciliation | view_daily_reconciliation |  | 1 | 0 | 0 | 0 | 0 | 0 | 0 | Referenced in enforcement code — **no spec names it**; path not traced |
| 110 | `void_till_deposit` | daily_reconciliation | view_daily_reconciliation |  | 1 | 1 | 0 | 0 | 0 | 0 | 2 | Referenced in enforcement code — path not yet traced (unverified) |
| 111 | `settle_remaining_deposit_balance` | daily_reconciliation | view_daily_reconciliation |  | 3 | 3 | 0 | 2 | 1 | 0 | 9 | Referenced in enforcement code — path not yet traced (unverified) |
| 112 | `receive_shortage_settlement_cash` | daily_reconciliation | settle_remaining_deposit_balance |  | 1 | 1 | 0 | 1 | 1 | 0 | 5 | Referenced in enforcement code — path not yet traced (unverified) |
| 113 | `view_own_employee_reconciliation_summary` | daily_reconciliation |  |  | 1 | 1 | 0 | 0 | 0 | 0 | 0 | Referenced in enforcement code — **no spec names it**; path not traced |
| 114 | `view_all_employee_reconciliation_summary` | daily_reconciliation | view_daily_reconciliation |  | 1 | 1 | 0 | 0 | 0 | 0 | 8 | Referenced in enforcement code — path not yet traced (unverified) |
| 115 | `correct_opening_float` | daily_reconciliation | view_daily_reconciliation |  | 1 | 1 | 0 | 0 | 0 | 0 | 0 | Referenced in enforcement code — **no spec names it**; path not traced |
| 116 | `view_sales_transactions_verification` | daily_reconciliation | view_daily_reconciliation |  | 1 | 1 | 0 | 0 | 2 | 0 | 13 | Referenced in enforcement code — path not yet traced (unverified) |
| 117 | `manage_sales_import` | daily_reconciliation | view_sales_transactions_verification |  | 2 | 1 | 0 | 0 | 1 | 0 | 4 | Referenced in enforcement code — path not yet traced (unverified) |
| 118 | `manage_bank_disputes` | daily_reconciliation | view_daily_reconciliation |  | 1 | 0 | 0 | 0 | 0 | 0 | 7 | Referenced in enforcement code — path not yet traced (unverified) |
| 119 | `process_till_refund` | daily_reconciliation | view_daily_reconciliation |  | 1 | 0 | 0 | 0 | 1 | 0 | 1 | Referenced in enforcement code — path not yet traced (unverified) |
| 120 | `view_finance_dashboard` | finance_overview |  |  | 2 | 1 | 0 | 0 | 0 | 0 | 4 | Referenced in enforcement code — path not yet traced (unverified) |
| 121 | `view_pos_import` | pos_import |  |  | 2 | 2 | 0 | 0 | 1 | 0 | 9 | Referenced in enforcement code — path not yet traced (unverified) |
| 122 | `manage_pos_import` | pos_import | view_pos_import |  | 1 | 1 | 0 | 0 | 0 | 0 | 3 | Referenced in enforcement code — path not yet traced (unverified) |
| 123 | `view_expenses` | expenses |  |  | 7 | 2 | 0 | 0 | 0 | 0 | 25 | Referenced in enforcement code — path not yet traced (unverified) |
| 124 | `create_expenses` | expenses | view_expenses |  | 5 | 1 | 0 | 0 | 0 | 0 | 11 | Referenced in enforcement code — path not yet traced (unverified) |
| 125 | `edit_expenses` | expenses | view_expenses |  | 1 | 1 | 0 | 0 | 0 | 0 | 2 | Referenced in enforcement code — path not yet traced (unverified) |
| 126 | `approve_expenses` | expenses | view_expenses |  | 1 | 1 | 0 | 0 | 0 | 0 | 6 | Referenced in enforcement code — path not yet traced (unverified) |
| 127 | `record_expense_payments` | expenses | view_expenses |  | 1 | 1 | 0 | 0 | 0 | 0 | 5 | Referenced in enforcement code — path not yet traced (unverified) |
| 128 | `manage_expense_categories` | expense_administration | view_expenses |  | 1 | 1 | 0 | 0 | 0 | 0 | 2 | Referenced in enforcement code — path not yet traced (unverified) |
| 129 | `manage_expense_types` | expense_administration | view_expenses |  | 1 | 1 | 0 | 0 | 0 | 0 | 1 | Referenced in enforcement code — path not yet traced (unverified) |
| 130 | `manage_expense_tags` | expense_administration | view_expenses |  | 1 | 1 | 0 | 0 | 0 | 0 | 1 | Referenced in enforcement code — path not yet traced (unverified) |
| 131 | `manage_recurring_expenses` | expense_administration | view_expenses |  | 1 | 2 | 0 | 0 | 2 | 0 | 1 | Referenced in enforcement code — path not yet traced (unverified) |
| 132 | `manage_payment_methods` | expense_administration |  |  | 1 | 1 | 0 | 0 | 1 | 0 | 1 | Referenced in enforcement code — path not yet traced (unverified) |
| 133 | `view_employee_balances` | employee_balances |  |  | 3 | 3 | 0 | 0 | 1 | 0 | 14 | Referenced in enforcement code — path not yet traced (unverified) |
| 134 | `manage_employee_balances` | employee_balances | view_employee_balances |  | 4 | 3 | 0 | 2 | 2 | 0 | 11 | Referenced in enforcement code — path not yet traced (unverified) |
| 135 | `create_balance_requests` | employee_balances | view_employee_balances |  | 1 | 1 | 0 | 0 | 0 | 0 | 2 | Referenced in enforcement code — path not yet traced (unverified) |
| 136 | `approve_balance_requests` | employee_balances | view_employee_balances |  | 1 | 1 | 0 | 0 | 0 | 0 | 0 | Referenced in enforcement code — **no spec names it**; path not traced |
| 137 | `view_expense_reports` | expense_reports |  |  | 1 | 3 | 0 | 1 | 2 | 2 | 9 | Referenced in enforcement code — path not yet traced (unverified) |
| 138 | `view_deposit_verification` | deposit_verification |  |  | 4 | 3 | 0 | 0 | 2 | 0 | 29 | Referenced in enforcement code — path not yet traced (unverified) |
| 139 | `import_bank_statement` | deposit_verification | view_deposit_verification |  | 1 | 2 | 0 | 0 | 0 | 0 | 7 | Referenced in enforcement code — path not yet traced (unverified) |
| 140 | `verify_deposits` | deposit_verification | view_deposit_verification |  | 0 | 1 | 0 | 0 | 0 | 0 | 16 | Referenced in enforcement code — path not yet traced (unverified) |
| 141 | `manual_match_deposits` | deposit_verification | verify_deposits |  | 2 | 1 | 0 | 0 | 1 | 0 | 16 | Referenced in enforcement code — path not yet traced (unverified) |
| 142 | `ignore_deposits` | deposit_verification | verify_deposits |  | 1 | 0 | 0 | 0 | 0 | 0 | 3 | Referenced in enforcement code — path not yet traced (unverified) |
| 143 | `delete_import` | deposit_verification | import_bank_statement |  | 1 | 1 | 0 | 0 | 0 | 0 | 2 | Referenced in enforcement code — path not yet traced (unverified) |
| 144 | `manage_settings` | settings |  |  | 4 | 3 | 0 | 1 | 2 | 0 | 12 | Referenced in enforcement code — path not yet traced (unverified) |
| 145 | `manage_branches` | settings |  |  | 1 | 1 | 0 | 5 | 5 | 0 | 23 | Referenced in enforcement code — path not yet traced (unverified) |
| 146 | `manage_obligations` | obligations | view_employees |  | 1 | 2 | 0 | 0 | 3 | 0 | 8 | Referenced in enforcement code — path not yet traced (unverified) |
| 147 | `manage_roles` | administration |  |  | 2 | 2 | 0 | 2 | 2 | 0 | 18 | Referenced in enforcement code — path not yet traced (unverified) |
| 148 | `monitor_audit_failures` | administration |  |  | 1 | 0 | 0 | 0 | 0 | 1 | 3 | Referenced in enforcement code — path not yet traced (unverified) |
| 149 | `view_towel_balances` | laundry_operations |  |  | 4 | 5 | 0 | 0 | 0 | 1 | 14 | Referenced in enforcement code — path not yet traced (unverified) |
| 150 | `create_towel_transfers` | laundry_operations | view_towel_balances |  | 1 | 2 | 0 | 0 | 0 | 0 | 9 | Referenced in enforcement code — path not yet traced (unverified) |
| 151 | `confirm_towel_receipt` | laundry_operations | view_towel_balances |  | 1 | 0 | 0 | 0 | 0 | 0 | 6 | Referenced in enforcement code — path not yet traced (unverified) |
| 152 | `adjust_towel_balances` | laundry_operations | view_towel_balances |  | 1 | 2 | 0 | 0 | 0 | 0 | 4 | Referenced in enforcement code — path not yet traced (unverified) |
| 153 | `configure_towel_usage_expectations` | laundry_operations |  |  | 1 | 0 | 0 | 0 | 0 | 0 | 3 | Referenced in enforcement code — path not yet traced (unverified) |
| 154 | `view_laundry_consumption_reports` | laundry_cost_reports |  |  | 0 | 1 | 0 | 0 | 0 | 1 | 4 | Referenced in enforcement code — path not yet traced (unverified) |
| 155 | `view_laundry_cost_reports` | laundry_cost_reports |  |  | 1 | 1 | 0 | 0 | 0 | 1 | 6 | Referenced in enforcement code — path not yet traced (unverified) |
| 156 | `manage_laundry_cost_settings` | laundry_cost_reports | view_laundry_cost_reports |  | 1 | 0 | 0 | 0 | 0 | 0 | 3 | Referenced in enforcement code — path not yet traced (unverified) |

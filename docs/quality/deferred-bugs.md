# Deferred bugs and technical issues

Backlog of bugs and technical issues found during the Modular Monolith migration that were **not** fixed in the task
that found them. Policy: critical issues (security, unauthorized access, financial / payroll corruption, irreversible
data loss, integrity failures affecting the current task) are fixed immediately; migration-blocking issues are fixed in
the pilot; everything else is recorded here and the pilot continues. Review this backlog at the end of every pilot and
before declaring the migration ready for API implementation.

**IDs are stable** (`BUG-NNN`, never reused or renumbered). Where an issue was first recorded in
`docs/architecture/next-pilot-selection.md`, its original ID is kept as **Source** so the two never diverge; the
architecture document stays the record of how it was found.

**Evidence levels:** *Confirmed* — shown by a test, a reproduction or unambiguous code; *Suspected* — code-evident but
not reproduced; *Improvement* — not a defect, a behaviour change needing a product decision.

**Statuses:** Open (not yet triaged for a slot) · Deferred (triaged, waiting for its milestone) · In Progress ·
Resolved (only after the fix and its focused verification completed). **Escalated** marks an issue that is critical
under the policy (or blocks the current pilot): it requires immediate remediation, is **not** deferred, and is listed
here only so its stable ID and history are kept.

## Summary

| ID | Title | Domain | Priority | Evidence | Status | Review milestone |
|---|---|---|---|---|---|---|
| BUG-001 | Laundry branch consumption report shows every branch when no branch is chosen | Inventory & Purchasing (Laundry) | **High — critical (unauthorized access)** | Confirmed | **Resolved** (`3139cf4`, was Escalated) | — |
| BUG-002 | Concurrent check-outs on one attendance record: last commit wins | Attendance & Payroll | Medium | Confirmed (reasoning) | **Resolved** — row lock in the punch path (`5ecf3e60`, PR #107, merge `090851f8`); two-connection regression example `88a1ef28` (PR #212, merge `e5493c33`, 2026-12-08) | — |
| BUG-003 | Audit failures inside a transaction are swallowed | Shared (`AuditLoggable`) | Medium (low likelihood) | Confirmed (real PostgreSQL failure, `audit_loggable_spec.rb`) | In Progress (`7437e29` + caller migration `382caa9` merged to `main` in PR #84, `3ab5277`; 4 owner decisions open) | Owner decisions |
| BUG-004 | Manual-entry / CSV attendance check the payroll lock without a row lock | Attendance & Payroll | Low | Suspected | Deferred | After Pilot 12 |
| BUG-005 | Permission payroll effect reads the open period without a lock | Attendance & Payroll | Low | Suspected | Deferred | After Pilot 12 |
| BUG-006 | Device punch reuses a soft-deleted attendance record | Attendance & Payroll | Low | Confirmed (pinned) | **Resolved** by `2a058acc` (PR #164, merge `1be98e29`, 2026-12-02; reconciled 2026-12-08) | — |
| BUG-007 | Advance repayment / deduction arithmetic uses Float | Attendance & Payroll | Low | Confirmed | Deferred | After Modular Monolith |
| BUG-008 | User update keeps new warehouse assignments when the update fails | Organization & Access / Inventory | Low | Confirmed (pinned) | Deferred | After Modular Monolith |
| BUG-009 | Laundry dashboard may pick an inactive laundry branch | Inventory & Purchasing (Laundry) | Low | Confirmed | Deferred | After Pilot 12 |
| BUG-010 | Bulk payment could mark a request paid without an Advance | Workforce | Low (unreachable today) | Suspected (theoretical) | Deferred | After Modular Monolith |
| BUG-011 | `stock_issue_import_spec` intermittent WebDriver failure in CI | Test infrastructure | Low | Confirmed (CI runs), cause unknown | Deferred (test fixes merged in PRs #72 / #73; stability not yet established) | After Pilot 12 |
| BUG-012 | Expenses table scrolls by 2 px at 1440 px with the macOS system font (`expenses_index_responsive_spec.rb` EN @ 1440 px) | Finance & Sales (UI layout) | Low | Confirmed, cause established (2026-10-22): real layout defect under San Francisco; CI fonts fit | **Resolved** (`b6ac0c9`, PR #63) | — |
| BUG-013 | Attendance can be created / edited in a finalized payroll month | Attendance & Payroll | Low | Improvement | Open | Product decision |
| BUG-014 | Laundry consumption report: branch picker and report scope resolve differently | Inventory & Purchasing (Laundry) | Low (usability / filter consistency) | Confirmed (code) | Open | Scope-rule decision |
| BUG-018 | Date-relative specs compute UTC dates; 24 examples fail every day 21:00–24:00 UTC | Test suite (dashboard, payroll, attendance API, custody) | Medium (full-suite gate) | Confirmed (reproduced with a fixed clock) | **Resolved** (`48240b7`, PR #62) | — |
| BUG-019 | English expenses table still overflows at list widths of ~860–900px (viewports ~1324–1364px) | Finance & Sales (UI layout) | Low | Confirmed (measured) | Open | Product / UX decision |
| BUG-015 | Goods receipt void racing approval may overwrite a decided approval status | Inventory & Purchasing | Medium (audit / status integrity; money still balances) | Confirmed (two-connection reproduction, Batch S M1) | **Resolved** (`3f16e92`, PR #60; receipt row lock in `GoodsReceiptVoider#call`) | — |
| BUG-016 | Concurrent voids of a confirmed goods receipt may reverse its stock twice | Inventory & Purchasing | Medium (stock quantity / cost integrity) | Confirmed (two-connection reproduction) | **Resolved** (`3f16e92`, PR #60; same receipt row lock) | — |
| BUG-017 | Concurrent voids of a stock issue, transfer or adjustment duplicate its stock reversal | Inventory & Purchasing | High (stock quantity / cost integrity) | Confirmed (two-connection reproduction) | **Resolved** (`6c2a20e`, PR #61; row lock in `Inventory::DocumentVoider#call`) | — |
| BUG-020 | Admin dashboard shows staff, requests and payroll periods outside the viewer's scope | Reporting (admin dashboard) | **High — critical (unauthorized access, cross-branch)** | Confirmed (request spec on the unchanged code) | **Resolved** (`60d851b`, PR #76; was Escalated) | — |
| BUG-021 | Deposit Verification "Missing" tab compares statement dates with the UTC date of `deposited_at` | Finance & Sales (deposit verification) | Medium (wrong missing-from-bank list around business midnight) | Confirmed (request reproduction) | Open | Next finance fix |
| BUG-022 | Deposit Verification has no tab or count for bank lines needing re-verification | Finance & Sales (deposit verification) | Low (visibility; shown elsewhere) | Improvement | Deferred | Next finance fix |
| BUG-023 | `auto_generator_spec.rb` fails all 11 examples on days 29–31 of the month (business timezone) | Test suite (payroll auto-generation) | Medium (CI fails on every branch three days a month) | Confirmed (CI run 40805819874; reproduced with a fixed clock) | **Resolved** (`d3261b4`, PR #86) | — |
| BUG-024 | Concurrency spec cleanup can find a worker connection still in use, skip truncation and cascade | Test suite (two-connection concurrency harnesses) | Medium (intermittent CI failure; leftover rows fail later specs; 4 CI occurrences 2026-10-29 – 10-31) | Observed (CI runs 40813098019, 41032431369, 41175458489, 41184004854); cause unconfirmed, not reproduced | **Resolved** by PR #98 (merge `3e0402cd`, 2026-11-02); no recurrence in 312 CI runs since (reconciled 2026-12-08) | — |
| BUG-025 | Inventory documents accept another business's warehouses and products (owner / unassigned users) | Inventory & Purchasing | **High — critical (cross-business stock writes and disclosure)** | Confirmed (request reproduction) | **Resolved** by `45c3693` (PR #87, merge `d108918c`, 2026-10-30; reconciled 2026-12-08). Existing rows not audited (BUG-027) | — |
| BUG-026 | Deleting a branch hard-deletes its attendance, device punches and legacy payroll periods | Organization & Access (branches) | **High — critical (irreversible data loss)** | Confirmed (characterization spec) | **Resolved** by `bc47ad7` + `b82c6b8` (PR #87, merge `d108918c`, 2026-10-30; reconciled 2026-12-08). Production not checked for branches deleted earlier | — |
| BUG-027 | Remaining models take business-owned foreign keys without a same-business guard | Cross-domain (≈33 models) | Medium (tenant isolation, per path) | Suspected (static inventory; inventory paths fixed under BUG-025) | Open | Before multi-business use |
| BUG-028 | `registrations_spec.rb` "invitation just inside the 7 days" fails locally when 7 calendar days cross a DST change | Test suite (sign-up) | Low (local runs in a DST time zone, a few days a year) | Confirmed (reproduced 2026-10-29; time-travel arithmetic shown) | **Resolved — obsolete** (2026-11-15: the invitation link and its 7-day example were removed) | — |
| BUG-029 | Laundry and stock-issue entry points accept an inactive branch for new operations | Laundry (towels), Inventory & Purchasing (stock issues) | Low–Medium (crafted request only; pickers list active branches) | Confirmed by spec (2026-10-30: 21 refusal examples fail on the unchanged code) | **Resolved** (`ce40a61`, `ad5e9dc`, `4d5b442`, `1e6feb3`, PR #88); stock-issue part (D3) **revised 2026-11-24**: warehouse status decides (uncommitted) | — |
| BUG-030 | Imported stock issues (and product-import opening balances) are dated with the UTC calendar date, not the business day | Inventory & Purchasing | Low (date-boundary window; period attribution in reports) | Confirmed (code; formula evaluated outside the app, no spec) | Open | Next Inventory & Purchasing fix |
| BUG-031 | Shift templates and template-applied assignments accept another business's shift or rule profile | Workforce (shifts; feeds attendance penalties / payroll) | **High** (cross-business config drives payroll deductions; needs a second business) | Confirmed (reproduced 2026-10-30, rolled-back transaction; regression specs fail on the unchanged code) | **Resolved** (`857506e`, PR #90) | — |
| BUG-032 | Remaining-deposit settlement writes a foreign, inactive or missing payment method into the append-only ledger | Finance & Sales (remaining deposit balances) | Medium (immutable ledger row; name disclosure; 500 on a missing id) | Confirmed (reproduced 2026-10-30) | **Resolved** (`c866b64`, PR #90) | — |
| BUG-033 | Bank statement import accepts another business's branch, and an out-of-scope branch of the same business | Finance & Sales (deposit verification) | Medium (name disclosure; branch-scope bypass) | Confirmed (reproduced 2026-10-30) | **Resolved** (`5631e9e`, `3107eb8`, PR #90) | — |
| BUG-034 | Laundry batches accept another business's towel type and operator | Inventory & Purchasing (Laundry) | Medium (user-name disclosure; ledger already guarded) | Confirmed (reproduced 2026-10-30) | **Resolved** (`1b25282`, PR #90) | — |
| BUG-035 | `bank_statement_transaction_deleted_statement_spec.rb` fails when the random reviewer name contains an apostrophe | Test suite (deposit verification request spec) | Low (intermittent CI failure; no application defect) | Confirmed (CI run 41032431369 attempt 1; rendered HTML in the log) | **Resolved** (`43bcf03`, PR #96) | — |
| BUG-036 | Salary advance eligibility specs fail on the last day of every month | Test suite (`advance_eligibility_calculator_spec.rb`) | Low (CI fails on every branch one day a month; no application defect) | Confirmed (CI runs 41172059334, 41172079070 on 2026-10-31) | **Resolved** (`62c03f5`, `cd18ec8`, PR #96) | — |
| BUG-037 | Check-in hint characterization spec depends on unordered query results | Test suite (`request_validation_reads_spec.rb`) | Low (intermittent CI failure; no application defect) | Confirmed (CI run 41172079070) | **Resolved** (`62c03f5`, PR #96) | — |
| BUG-038 | Daily-employee advance limit model spec fails on the 1st–9th of every month | Test suite (`employee_request_spec.rb`) | Low (CI fails on every branch nine days a month; no application defect) | Confirmed (CI run 41397083807 on PR #98, 2026-11-02; reproduced locally) | **Resolved** (`99ba409`, PR #99) | — |
| BUG-039 | Device clocks not moved back at the end of Egypt DST: punches refused or stored one hour late; Nasr City device silent | Attendance & Payroll (device integration / operations) | **High** (lateness and payroll inputs; device 2 punches start expiring 2026-11-06) | Confirmed (rejections) / Suspected (accepted punches one hour late) | Open | Operations decision (before 2026-11-06) |
| BUG-040 | Rule-profile grace / expected hours depend on the attendance source (mobile and recomputations yes; device and manager edits no) | Attendance & Payroll | Medium (no live effect: 0 rule profiles on 2026-11-02; becomes payroll-relevant with the first profile) | Confirmed (code; pinned by `punch_recalculation_spec.rb`) | Open | Product decision (before the first rule profile) |
| BUG-042 | Employee form accepts another business's department | Organization & Access / Workforce (employee department) | Medium (cross-business reference: foreign name shown, counted in the other business's departments, cleared by its hard delete; needs a second business) | Confirmed (request spec on the unchanged code, 2026-11-03) | **Resolved** (`22823dc`, PR #108) | — |
| BUG-043 | Till custody flows resolve the cashier's branch with the UTC calendar date (`Date.current`), not the business day | Finance & Sales (till custody / daily reconciliations) | Medium (only near the business-day rollover AND with a shift-assignment change at that boundary) | Suspected (code; same mechanism Confirmed for `OpeningFloatsController` by `opening_floats_spec.rb`) | Deferred | Next Finance & Sales till-custody fix |
| BUG-044 | Biometric device create, edit, branch reassignment, token regeneration and delete write no audit entry | Attendance & Payroll (device administration) | Low–Medium (configuration, not money; every punch log records its own branch, so attribution stays traceable) | Confirmed (code reading, 2026-11-03) | Deferred | Before devices are managed by more than the owner, or the next device-administration change |
| BUG-045 | Draft Regenerate drops entry notes, API-added cash incentives and adjustment line-item review state | Attendance & Payroll (payroll regeneration) | Medium (an API cash incentive silently leaves net pay; draft periods only; the pre-regenerate snapshot shows the change) | Confirmed (reproduction 2026-11-04, rolled-back test transaction) | Deferred | Next payroll-regeneration change, or before the API incentive endpoint is used on draft periods |
| BUG-047 | JSON API declares routes whose actions or controller do not exist (`/api/v1/shifts/new`, `/api/v1/shift_assignments/new` and their `edit`; every `/api/v1/users` route except nested salary profiles) | Workforce / Organization & Access (API routing) | Low (no data effect; a client gets not-found) | Confirmed (code reading + route inventory, 2026-11-13) | **Resolved** by `1879cfda` (2026-11-13, on `main`) | — |
| BUG-048 | Advances on a Purchase Request with several line suppliers are not attributed to a supplier | Inventory & Purchasing / Finance & Sales (purchase request advances) | Low (no money is lost or double-counted; attribution only) | Improvement (owner decision 2026-11-13) | Open | Product decision, before advances are used on multi-supplier requests at scale |
| BUG-049 | Company cash / bank funding of a responsible employee's custody has no company-side ledger entry | Finance & Sales (custody ledger, purchase request advance funding) | Medium (accounting completeness; no money is double-counted) | Known limitation (owner decision 2026-11-13: defer a Cash / Bank Account ledger) | Open | Before company cash / bank balances are reported from WorkPulse |
| BUG-050 | Goods Receipts list loads each receipt's lines to show its total | Inventory & Purchasing (goods receipts list) | Low (performance only; one query per listed receipt) | Performance (found in the 2026-11-14 engineering audit; owner decision: separate task) | Open | Before the receipts list is paginated beyond its current page size or slows |
| BUG-051 | Devise self-service account routes (`/users/edit`, `PATCH`/`PUT /users`, `DELETE /users`) are live and bypass Organization & Access | Organization & Access (authentication) | Medium (a signed-in user can change their own email / password or delete their own account without the admin rules or an audit entry) | Confirmed (routes and code reading, 2026-11-15); impact not reproduced | **Resolved** by `57d8e82c` (PR #207, merge `bde20c95`, 2026-12-08); reproduced before the fix (self-delete and unaudited password change). Not deployed | — |
| BUG-052 | A bulk shortage settlement into custody cannot be reversed | Finance & Sales (Remaining Deposit Balance, custody ledger) | Medium (an erroneous settlement — wrong recipient, wrong days — cannot be corrected inside WorkPulse; no money is lost or double-counted) | Known limitation (owner decision 2026-11-15: no reversal in the bulk-settlement change) | Open | Before bulk custody settlement is used routinely, or at the first erroneous settlement |
| BUG-053 | Dispute reserve / release and shortage reassignment write a Remaining Deposit Balance without the shortage lock | Finance & Sales (Remaining Deposit Balance, Bank Disputes) | Medium (a race with a settlement, write-off or bulk custody settlement of the same balance could overwrite its remaining amount / status with a stale value) | Suspected (code reading 2026-11-15; not reproduced) | Open | Next Bank Dispute or Remaining Deposit Balance change |
| BUG-054 | Bulk-settle index specs fail from 16 Nov 2026 (fixed DR dates fall out of the 14-business-day index window) | Test suite (Finance & Sales, Daily Reconciliation index) | Medium (CI `test` job red on `main` and every branch from 2026-11-16) | Confirmed (CI run 43827866157; reproduced with a fixed clock) | **Resolved** (fixed in the PR that adds this entry) | — |
| BUG-055 | Product form's nested per-warehouse settings write warehouses outside the user's warehouse scope | Inventory & Purchasing (product form) | **High — critical (unauthorized access)** | Confirmed (request spec) | **In Progress** (fix on `security/product-warehouse-settings-scope`, not reviewed / merged; Escalated) | Phase 0 review |
| BUG-056 | Low-stock alerts ignore the product's "Low Stock Level"; three thresholds with three different rules | Inventory & Purchasing (low stock) | Medium (wrong or missing purchasing alerts) | Confirmed (code) | **Resolved** (branch `chore/remove-product-level-stock-settings`, pending merge) | — |
| BUG-057 | Configuring one warehouse's threshold silences every other warehouse of that product | Inventory & Purchasing (low stock) | Medium (stock-outs not alerted) | Confirmed (code) | Deferred | Warehouse availability Phases 2–5 |
| BUG-058 | Total-stock low-stock fallback hides a warehouse's shortage; scoped users see it labelled "All warehouses" | Inventory & Purchasing (low stock) | Medium | Confirmed (code); scoped-user label Suspected | **Resolved** (branch `chore/remove-product-level-stock-settings`, pending merge) | — |
| BUG-059 | Untracked products with ledger stock are left out of stock valuation reports | Inventory & Purchasing (reports) | Medium (understated stock value) | Confirmed (code; 8 such products in local development data) | Deferred | Warehouse availability Phase 4 (N8) |
| BUG-060 | Low-stock purchase picker suggests quantity 1 when no reorder quantity is set | Inventory & Purchasing (purchase requests) | Low | Confirmed (code) | Deferred | Warehouse availability Phase 4 |
| BUG-061 | Product create / update — including threshold and warehouse-setting changes — writes no audit entry | Inventory & Purchasing (products) | Medium (traceability) | Confirmed (code) | **Partially resolved** (warehouse settings: Phase 2, PR #153, not merged — the product form no longer writes them; product-level edits still unaudited, Deferred) | Warehouse availability Phase 4 (product-level edits) |
| BUG-062 | Product import writes thresholds only to the product-level "Low Stock Level", which no alert reads | Inventory & Purchasing (product import) | Low | Confirmed (code) | Deferred | Warehouse availability Phase 4 (N9) |
| BUG-063 | Destroying a product removes every warehouse's settings, including warehouses outside a scoped user's reach | Inventory & Purchasing (products) | Low (only products with no inventory history) | Confirmed (request spec) | **In Progress** (Phase 1 unit 5, on PR #153's branch, not merged) | Phase 1 review |
| BUG-064 | Deleting a product referenced only by a purchase request line (or laundry consumption, stock issue import row, legacy variant) fails with a foreign-key error (500) | Inventory & Purchasing (products) | Low (no data lost; the delete rolls back) | Confirmed (spec) | **In Progress** (fixed with BUG-063, Phase 1 unit 5) | Phase 1 review |
| BUG-065 | Laundry batch consumption takes stock from any warehouse of the business, ignoring the user's warehouse scope | Inventory & Purchasing (Laundry) | Medium (reachable only by a role saved before `record_batch_consumption` left the registry, and owners) | Confirmed (request spec) | **In Progress** (fixed in `6f910a83`, PR #153, not merged) | PR #153 review |
| BUG-066 | Successful product deletion shows a missing-translation flash (`inventory.products.destroyed` absent in EN and AR) | Inventory & Purchasing (products, i18n) | Low | Confirmed (request spec) | **In Progress** (Phase 1 unit 5) | Phase 1 review |
| BUG-067 | Product import crashes (500) when its opening-balance adjustment is refused (e.g. a row with stock but no unit cost) | Inventory & Purchasing (product import) | Low (nothing is imported; the reason is lost) | Confirmed (request spec) | **In Progress** (Phase 1 unit 6, on PR #153's branch, not merged) | Phase 1 review |
| BUG-068 | A parent product's page (and its children list) crashes (500) whenever the parent has child products: the child stock totals nest SUM inside SUM | Inventory & Purchasing (products) | Medium (the page of every product family fails) | Confirmed (request spec; reproduced on `main`'s query) | **Resolved — obsolete** (Product Family removed; branch `chore/remove-product-level-stock-settings`, pending merge) | — |
| BUG-069 | `common.yes` / `common.no` are missing in EN and AR: the unquoted YAML keys `yes:` / `no:` load as booleans, so every Yes/No badge shows a humanized missing-translation fallback (English "Yes" in the Arabic UI) | Shared (i18n) | Low | Confirmed (request spec) | **In Progress** (Phase 2, on PR #153's branch, not merged) | Phase 2 review |
| BUG-075 | Payroll recommendations name employees and branches outside the viewer's scope (lateness, schedule-adjustment and missing-check-out signals are business-wide) and score every employee one query at a time | Attendance & Payroll (Payroll::RecommendationEngine; read by Reporting) | Medium (exposure limited to view_payroll + view_payroll_analytics holders) | Confirmed (code read) | **Open** — deferred (owner decision D4, 2026-12-02) | Separate task |
| BUG-082 | Recurring expenses are judged due on the server's UTC calendar date, not each business's business day | Finance & Sales (recurring expenses) | Medium (an expense generated a day early or late around the business-day rollover; schedule attribution) | Confirmed (fixed-clock specs on the unchanged code, 2026-12-08) | **Resolved** by `4b253db2` (PR #209, merge `62835ac4`, 2026-12-08). Not deployed | — |
| BUG-083 | API attendance summary report admits `view_employees` / `manage_employees` holders without `view_attendance` | Attendance & Payroll (JSON API report) | High (unauthorized read of per-employee attendance; branch-scoped) | Confirmed (code read, permissions audit 2026-11-28 F2) | **Resolved** — re-landed by PR #233 (merge `f363545c`, 2026-12-11) after PR #222 had been merged into its stale stack branch and never reached `main` (audit H2); not deployed | — |
| BUG-084 | Payroll entry totals mix Float arithmetic into money; the minutes overtime override can round one cent off | Attendance & Payroll (entry totals) | Low (±0.01 on a minutes-overridden overtime figure; no other observed difference) | Confirmed (Ruby reproduction, 2026-12-13) | **Open** — deferred; calculation change needs owner approval | — |
| BUG-085 | First concurrent use of a messaging channel can answer 500 (`ChannelState.for!` rescue inside an aborted transaction) | Messaging (circuit breaker) | Low (one request, once per channel per database, ever) | Confirmed (two-connection spec, 2026-12-19) | **Resolved** (2026-12-19, uncommitted on `feature/auth-modernization`) | — |
| BUG-086 | OTP delivery fell back to a merely enabled (not live) SMS channel after a WhatsApp rejection | Identity / Messaging (OTP channel fallback) | Low (Production: none, SMS disabled; development: a code screen with no message) | Confirmed (local Meta test, 2026-12-24) | **Resolved** (2026-12-24, WhatsApp OTP consolidation, owner decision D1) | — |

---

## BUG-001 — Laundry branch consumption report shows every branch when no branch is chosen

* **Source:** TD-P11-1 (`next-pilot-selection.md` §26.4). **Discovered:** 2026-10-19. **Status:** **Resolved** by `3139cf4`
  "fix: enforce branch scope in laundry consumption reports" (2026-10-21; was Escalated — immediate remediation).
* **Domain / files:** Inventory & Purchasing (Laundry) — `app/controllers/laundry/reports/branch_consumption_controller.rb:33-42`
  (`#scoped_branch_id`, line 34), `app/services/laundry/branch_towel_consumption_report.rb:78`.
* **Observed:** `#scoped_branch_id` returns `nil` when `branch_id` is blank, before the scope check; the report filters
  by branch only when one is given. `view_laundry_consumption_reports` is in `BRANCH_SCOPABLE_PERMISSIONS`.
* **Expected vs actual:** a branch-scoped viewer should see only their branches; opening the report with no filter (the
  default page) shows every sales branch's towel counts and laundry cost totals, in HTML and CSV (same business).
* **Impact:** cross-branch data exposure (operational / cost data) — **unauthorized access, so critical under the
  policy: escalated, not deferred.**
* **Evidence:** Confirmed by code. `spec/requests/laundry/cost_reports_authorization_spec.rb:58-67` cannot catch it (the
  other branch has no transfers, so it could never appear).
* **Reason not fixed yet:** found during a read-only risk review (2026-10-21); F-A5 was prioritised first.
* **Recommended fix:** when no branch is given and the viewer is not business-scoped, restrict the report to the
  viewer's allowed branch ids (`BranchScope#for_scope`); keep the explicit-`branch_id` clamp.
* **Regression tests:** another branch's real transfers hidden for a branch-scoped viewer (HTML and CSV); owner and
  business-scoped viewer still see all; an explicit out-of-scope `branch_id` still clamped.
* **Review milestone:** immediate — the next task, before further laundry / reporting work.
* **Resolution:** the report takes the viewer's branch scope (`branch_ids:`; nil for owner / business scope, `[]` for
  none) and applies it in the query; the controller resolves it once, so the page, totals and CSV share one scoped
  result; an out-of-scope `branch_id` is still clamped to the first allowed branch. Also fixed: a viewer with no allowed
  branch got every branch for an explicit `branch_id`. Verified by
  `spec/requests/laundry/branch_consumption_scope_spec.rb` (10, real transfers from two branches; the original
  controller fails 5) and the focused laundry set (181 examples, 0 failures, normal and `CI=1`, seeds 20261021 and 7).

## BUG-002 — Concurrent check-outs on one attendance record: last commit wins

* **Source:** §35 residual risk. **Discovered:** 2026-10-20. **Status:** **Resolved** (2026-12-08: PR #212
  merged, merge `e5493c33`; was In Progress, earlier Deferred). The device punch path now row-locks the record before applying the punch —
  `AttendanceRecord.active.lock.find_or_initialize_by` in `app/services/attendance/punch_service.rb` (commit
  `5ecf3e60`, PR #107, merge `090851f8`, 2026-11-03; the code comment cites BUG-002) — and the mobile check-out locks
  it too (`record.lock!`, `app/services/attendance/check_out_service.rb`). The two-connection regression example
  below was added by PR #212 (commit `88a1ef28`, merge `e5493c33`); it fails with the lock removed (the earlier
  punch overwrites the later check-out) and passes with it.
* **Domain / files:** Attendance & Payroll — `app/services/attendance/punch_service.rb` (`#process`,
  `#perform_check_out`).
* **Observed:** two device punches for an *existing* record both read the old state and both update it; there is no
  row lock on the attendance record (only the shared `FOR SHARE` payroll-period lock).
* **Expected vs actual:** the latest punch should be the check-out and the second a `rejected_spam` / no-op; the last
  commit wins instead, which can keep the earlier check-out, and two `check_out` logs are written.
* **Impact:** wrong worked / early-leave minutes, which feed payroll; no HTTP error.
* **Evidence:** Confirmed by code and PostgreSQL READ COMMITTED reasoning; not reproduced by a test.
* **Reason for deferral:** narrow window (simultaneous punches of one employee); the first-punch insert race was the
  urgent part (fixed, `b14744a`); the lock design was explicitly deferred.
* **Recommended fix:** a per-employee transaction-level advisory lock (or `FOR UPDATE` on the record) before the lookup;
  lock order period `FOR SHARE` → employee lock → record → log.
* **Regression tests:** two-connection example in `spec/services/attendance/punch_period_lock_spec.rb` — two check-outs
  of one record, the later time wins, one `check_out` log.
* **Review milestone:** none — Resolved 2026-12-08.

## BUG-003 — Audit failures inside a transaction are swallowed

* **Source:** F-A4 (§29). **Discovered:** 2026-10-20. **Status:** **In Progress** — core fix `7437e29` and the
  fail-closed caller migration `382caa9` were merged to `main` on 2026-10-28 (PR #84, merge commit `3ab5277`). The
  owner decisions under *Remaining work* are open, so the bug is not resolved.
* **Domain / files:** shared — `app/models/concerns/audit_loggable.rb` (`log_audit`, `log_audit!`); 123 call sites
  after `382caa9` (static scan, 2026-10-28): 10 `log_audit!` (two of them conditional) and 113 `log_audit`.
* **Observed (before `7437e29`):** `log_audit` rescued and logged any exception. A database-level `AuditLog` insert
  failure inside a PostgreSQL transaction aborts it, but the rescue hid that; when the audit was the last statement,
  the COMMIT silently became a ROLLBACK while the service returned success (when SQL followed, it raised instead).
* **Expected vs actual:** a failed audit should either roll back visibly or not affect the main operation; the main
  operation could be lost while reported as successful.
* **Impact:** a payment / approval reported as done but not persisted (if an audit insert ever fails at the database).
* **Evidence:** Confirmed. 2026-10-27 (DR bank-matching review): the PostgreSQL half reproduced — after a swallowed SQL
  error inside `ActiveRecord::Base.transaction`, the block returns normally and COMMIT silently becomes ROLLBACK.
  2026-10-28: `spec/models/concerns/audit_loggable_spec.rb` forces a real foreign-key violation on the audit insert;
  run against the old `log_audit` body, 10 of its 12 targeted examples fail. No production audit failure is known.
  The transactional RSpec fixtures had hidden it: they wrap each example in a non-joinable transaction, so a service
  transaction becomes a savepoint whose RELEASE raises after an abort instead of committing silently.
* **Decision (owner, 2026-10-28):** fail-open by default — an otherwise valid operation completes when only its audit
  write fails, and the failure is reported. Fail-closed only where the audit row is the sole record of overwritten or
  deleted financial state, a required correction history, or a repair event.
* **Core fix — `7437e29`** "fix: isolate audit writes in a savepoint and report audit failures (BUG-003)":
  * The entry is written in its own savepoint (`AuditLog.transaction(requires_new: true)`): an audit-only database
    error rolls back only the audit insert, and the caller's transaction continues and commits.
  * Audit-only means the caller's transaction is still usable afterwards (a `SELECT 1` on the failure path). Re-raised
    instead: `ConnectionNotEstablished`, `ConnectionFailed`, `AdapterTimeout`, `SerializationFailure`, a
    `PG::InFailedSqlTransaction` / `PG::ConnectionBad` anywhere in the cause chain (the caller's transaction was
    already aborted), or a transaction left unusable. A deadlock, lock or statement timeout on the audit insert is
    audit-only (Rails: on PostgreSQL, savepoint errors do not invalidate the parent transaction).
  * Each audit-only failure is logged once (`[AuditLog] Failed to write audit entry {…}`) and reported once through
    `Rails.error.report` (`handled: true`, `severity: :error`, `source: "audit_log.work_pulse"`). The context holds
    ids (actor, business, auditable), the action, change / metadata **keys**, the error class and PostgreSQL schema
    identifiers (SQLSTATE, table, column, constraint) or invalid attribute names — no values and no error message. A
    failure while reporting never replaces the audit failure.
  * `log_audit` still returns the `AuditLog`, or `nil` on an audit-only failure. New `log_audit!` raises
    `AuditLoggable::AuditWriteFailed` (an `ActiveRecord::ActiveRecordError`; the original error is its `cause`) after
    the same single report, for operations whose audit entry must exist.
  * No caller changed in `7437e29`; the caller migration below is `382caa9`.
* **Caller migration — `382caa9`** "fix: enforce audit persistence for critical business operations (BUG-003)".
  Fail-closed (`log_audit!`; a failed audit rolls the operation back and the service returns a failed Result, message
  `audit_log.errors.write_failed` unless noted) where the audit row is the only record of the change:
  * `Finance::SessionAmountsEditor`, `Finance::DayCloseEditor` — amounts overwritten in place; the entry holds their
    previous values.
  * `Finance::BankStatements::Unmatcher#release!` — the match row is hard-deleted; the entry is the only record of the
    released deposit. Shared by `Unmatcher`, `Deleter` (nothing released, statement not deleted), `TillDepositVoider`
    (deposit not voided) and `StaleMatchRepair` (outcome `:failed`; the entry is the repair's evidence).
  * `BankStatements::Ignorer`, only for a matched line (it deletes the match); the entry now also records
    `previous_till_deposit_id`. Unmatched lines — and so `BulkIgnorer` — stay fail-open.
  * `BankDisputes::CaseUpdater` case notes — stored only in the entry (a failure rolls back the whole update call).
  * `Employee::InsuranceProfileUpdater` updates — contribution amounts overwritten in place; creation stays fail-open.
  * `Inventory::GoodsReceiptCancelledApprovalNormalizer` — repair evidence; the receipt is reported as failed and
    left unchanged.
  * `Finance::DepositorAssigner` and `DepositResponsibilityTransferRequester` / `…Rejecter` — already fail-closed;
    their `raise … unless logged` became `log_audit!`, same `deposit_transfer_audit_failed` message.
  * Unchanged and already fail-closed: `OrganizationAccess::DeleteUser` and the `finance.rake` backfill
    (`AuditLog.create!` directly). Every other call site is fail-open: its change is recorded on its own rows
    (stamped columns, ledgers, child records) or it is a view audit.
* **Verification (local, 2026-10-28, before the merge):**
  * `spec/models/concerns/audit_loggable_spec.rb` 17 / 0; `audit_loggable_commit_path_spec.rb` 2 / 0 — the production
    COMMIT path without the transactional fixture: against the old `log_audit` body its fail-open example fails
    exactly as in production (the service reports success, the committed row is unchanged).
  * Caller examples with a real PostgreSQL failure of the audit insert (`spec/support/audit_failure_helpers.rb`, a
    foreign-key violation): every migrated caller refuses and leaves no partial change; with `log_audit!` made
    fail-open, 15 of the 19 selected examples fail (the four that pass are the fail-open ones). Fail-open examples:
    unmatched ignore, bulk ignore with failures on later lines inside the batch transaction, the deposit `void` entry
    followed by more SQL, a ticket number, a new insurance profile.
  * Regression run — `spec/models/concerns`, `spec/services/{finance,employee,inventory}`, `spec/requests/finance`,
    the goods-receipt status, user-deletion and insurance request specs, `spec/characterization/{workforce,
    inventory_purchasing}`, the advance-payment concurrency spec and `spec/architecture`: 3,169 examples, 1 failure —
    `spec/characterization/workforce/request_validation_reads_spec.rb:530`, an order-dependent assertion on the
    recent check-in hint (`Requests::RequestFormReads#recent_check_ins` returns rows "in the order the store returns
    them"; the spec pins a byte-exact order); it passes 3 / 3 alone and is unrelated to auditing.
  * One earlier combined run had an unreproduced failure in
    `spec/services/finance/bank_statements/match_concurrency_spec.rb:392` whose cleanup was skipped, leaving rows that
    failed later examples; the cause was not captured. The spec passed 13 / 0 in four further runs and the same
    combined set passed 320 / 0.
  * RuboCop: no offenses on the 31 changed Ruby files; Brakeman: 0 warnings. The full suite was not run locally.
* **Merge (2026-10-28):** PR #84 (https://github.com/abeinoo/Workpulse/pull/84), `fix/bug-003-audit-savepoint` →
  `main`, merge commit `3ab5277aa85fd89a2461554c6556f014306355f2` on base `48dbf02`, with all four BUG-003 commits
  (`7437e29`, `9d3ec75`, `382caa9`, `d03777f`). CI on the pull request head `d03777f`: 5 / 5 jobs green. Post-merge
  CI on `3ab5277`: `test` 10,062 examples / 0 failures, `system-test` 221 / 0, `scan_ruby` no security warnings or
  vulnerable gems, `lint` and `scan_js` passed. Not deployed; no production verification yet.
* **Risk:** `Rails.error.report` receives the original exception, whose message can include PostgreSQL's DETAIL line
  (row values). No error subscriber is configured in `app/`, `config/`, `lib/` or the `Gemfile` (checked 2026-10-28),
  so today the report reaches nothing beyond the log line; any subscriber added later must scrub messages.
* **Remaining work — owner decisions** (each caller stays fail-open until decided):
  * `Salary::ProfileCorrector` — edits salary amounts in place and its entry records changed field names only, so
    fail-closed would protect no values: record before / after values and fail closed, or make corrections
    append-only (TD-AP4).
  * `Payroll::ObligationEditor` — overwrites obligation amounts with before / after values in its entry, but the
    update, payroll recalculation and audit are not in one transaction, so fail-closed needs that restructuring.
  * `Finance::OpeningFloatAmountsEditor` — overwrites staged opening-float amounts; its entry holds only a count, no
    values (no spec covers this service).
  * `Inventory::StockIssueEditor` — reopening clears an approval decision and line edits overwrite lines; whether that
    approval and line history must be retained.
  * Also: whether the transfer requester / rejecter stay fail-closed (their rows record the change); whether view
    audits (`Payroll::EntryViewAudit`, `Salary::ViewAudit`) must fail closed; whether logs may carry filtered values.
* **Separate follow-ups** (not BUG-003; they do not block its resolution):
  * A Rematch deletes earlier auto-matches (`DepositVerification::MatchingEngine#reset_rematchable!`) and audits only
    changed new matches, so a lost earlier match is never audited — to be registered separately.
  * The order-dependent `request_validation_reads_spec.rb:530` (under *Verification*) — registered as BUG-037
    (resolved, PR #96).
  * The unreproduced `match_concurrency_spec.rb:392` failure whose cleanup was skipped — see BUG-024.
* **Regression tests:** `spec/models/concerns/audit_loggable_spec.rb`, `audit_loggable_commit_path_spec.rb`, and the
  BUG-003 examples in the migrated callers' specs (`spec/services/finance/{session_amounts_editor,day_close_editor,
  till_deposit_voider,depositor_assigner,deposit_responsibility_transfer_requester,…_rejecter}_spec.rb`,
  `spec/services/finance/bank_statements/{unmatcher,ignorer,bulk_ignorer,deleter,stale_match_repair}_spec.rb`,
  `spec/services/finance/bank_disputes/case_updater_spec.rb`,
  `spec/services/employee/insurance_profile_updater_spec.rb`,
  `spec/requests/inventory/goods_receipt_status_consistency_spec.rb`).
* **Review milestone:** the owner decisions above (the merge with green CI is done: PR #84, `3ab5277`).

## BUG-004 — Manual-entry / CSV attendance check the payroll lock without a row lock

* **Source:** §33 residual risk (decision D-L2). **Discovered:** 2026-10-20. **Status:** Deferred.
* **Domain / files:** Attendance & Payroll — `app/services/attendance/bulk_manual_entry_service.rb:116-120`
  (`#period_locked?`, plain `find_by`); the manual-records CSV import path.
* **Observed:** the locked-period check reads the payroll period without a lock, the same race class TD-T-1 fixed for
  device punches (`5925411`).
* **Expected vs actual:** an entry should never land in a month finalized concurrently; a finalization committing
  between the check and the write is not seen.
* **Impact:** attendance written into a just-finalized month (entries computed without it).
* **Evidence:** Suspected — code-evident, window is one request; not reproduced.
* **Reason for deferral:** explicitly kept out of TD-T-1's scope (D-L2).
* **Recommended fix:** the TD-T-1 pattern — `PayrollPeriod.lock("FOR SHARE")` inside a transaction around the write.
* **Regression tests:** two-connection example modelled on `spec/services/attendance/punch_period_lock_spec.rb`.
* **Review milestone:** after Pilot 12.

## BUG-005 — Permission payroll effect reads the open period without a lock

* **Source:** new (noted during the F-A7 approval-race investigation). **Discovered:** 2026-10-21. **Status:** Deferred
  (triaged 2026-10-22, `next-pilot-selection.md` §47: lock the period in the approval transaction).
* **Domain / files:** Attendance & Payroll — `app/services/payroll/permission_applier.rb` (`#open_period_covering`,
  plain `where.not(status: %w[finalized paid]).first`).
* **Observed:** approving a late-permission / early-leave request rewrites a payroll line item of the open period; the
  period is read without a lock, so a concurrent finalization is not serialized with it.
* **Expected vs actual:** a permission effect should not change an entry of a period being finalized; it may.
* **Impact:** a line item changed in a just-finalized period.
* **Evidence:** Suspected — code-evident, not reproduced; same race class as BUG-004.
* **Reason for deferral:** found outside the F-A7 scope; low likelihood.
* **Recommended fix:** read the period `FOR SHARE` (or `FOR UPDATE`) inside the approval transaction (approval is one
  transaction since `0c0b57b`; lock order request → period → entry).
* **Regression tests:** two-connection example — a permission approval paused after its period read vs
  `Payroll::Approver.advance`.
* **Review milestone:** after Pilot 12.

## BUG-006 — Device punch reuses a soft-deleted attendance record

* **Source:** AP-D3 (`next-pilot-selection.md` §10, found in the Pilot 1 M1 characterization, §13); recorded here on
  2026-10-20 as new during the concurrent first-punch investigation. **Discovered:** 2026-10-06 (AP-D3). **Status:**
  **Resolved** by `2a058acc` — merged into `main` in PR #164, merge commit `1be98e29` (2026-12-02; reconciled
  2026-12-08). Verified on `main` `1a16acc2`: every work-date lookup in the punch, check-out, Manual Entry and CSV
  paths uses `AttendanceRecord.active`; migration `20261201130000` replaces the unique index with
  `index_attendance_records_active_user_work_date` (`WHERE deleted_at IS NULL`, in `db/schema.rb`); the AP-D3 example
  in `spec/characterization/attendance_payroll/punch_service_spec.rb` asserts the decided outcome (it skips only when
  the partial index is absent, which `db/schema.rb` rules out in CI). Deployment and the Production migration were
  not verified (no Production access). **Decision (owner, 2026-12-01):** a
  soft-deleted record is history — never restored or reused; the punch starts a new active record and nothing is
  carried over. Every work-date lookup (punches, check-in/out, Manual Entry, CSV import, mobile API, corrections,
  permission payroll effects) uses the active record; the full unique index becomes the partial index
  `(user_id, work_date) WHERE deleted_at IS NULL` (migration pending approval — the code and the migration must ship
  together). The AP-D3 example is updated to the decided outcome.
* **Domain / files:** Attendance & Payroll — `app/services/attendance/punch_service.rb:93`
  (`AttendanceRecord.find_or_initialize_by(user:, work_date:)`, no `active` scope; no default scope on the model); the
  unique index `index_attendance_records_on_user_id_and_work_date` is not partial.
* **Observed (code):** for a work date whose record was soft-deleted (`deleted_at` set), the lookup finds the deleted
  record and the punch updates it; `deleted_at` stays set.
* **Expected vs actual:** a punch on a day whose record was deleted should create a visible record or be refused
  explicitly; it may update a record that stays deleted (invisible to active scopes).
* **Impact:** a device punch silently disappears from attendance and payroll inputs.
* **Evidence:** Confirmed — pinned as current behaviour (`KNOWN DEFECT AP-D3`) in
  `spec/characterization/attendance_payroll/punch_service_spec.rb:112-124`.
* **Reason for deferral:** found outside the first-punch race scope; behaviour decision needed (restore, refuse, or
  log).
* **Recommended fix:** decide the rule, then apply it in `PunchService` (and check the same lookup in the CSV import).
* **Regression tests:** a punch on a work date with a soft-deleted record — the decided outcome, and its punch log
  (update the pinned AP-D3 example accordingly).
* **Review milestone:** — (resolved).

## BUG-007 — Advance repayment / deduction arithmetic uses Float

* **Source:** F-A6 (§29). **Discovered:** 2026-10-20. **Status:** Deferred.
* **Domain / files:** Attendance & Payroll — `app/services/payroll/advance_deductor.rb:31` (`remaining_amount.to_f`),
  `app/models/advance.rb:16` (`amount.to_f`).
* **Observed:** money converted to Float before arithmetic, rounded to 2 decimals afterwards.
* **Expected vs actual:** money in `BigDecimal` throughout (CLAUDE.md money rules); Float can drift at the cent level.
* **Impact:** possible one-cent differences in deductions or remaining balances.
* **Evidence:** Confirmed by code; no observed wrong amount.
* **Reason for deferral:** low impact; touches payroll calculation, best done with payroll characterization.
* **Recommended fix:** `to_d` instead of `to_f` in both places.
* **Regression tests:** amounts that drift in Float (e.g. repeated 0.1 / 0.7 deductions) keep exact `BigDecimal`
  results.
* **Review milestone:** after Modular Monolith completion.

## BUG-008 — User update keeps new warehouse assignments when the update fails

* **Source:** TD-W-1 (§28.3). **Discovered:** 2026-10-20. **Status:** Deferred.
* **Domain / files:** Organization & Access / Inventory & Purchasing — `app/models/user.rb:39`
  (`has_many :assigned_warehouses, through: :warehouse_assignments`), `Admin::UsersController#update`.
* **Observed:** the `has_many :through` ids writer saves join rows immediately during `assign_attributes`.
* **Expected vs actual:** a failed update (422) or a refused role change should change nothing; the new warehouse
  assignments are kept.
* **Impact:** form not atomic; no authority gained (the actor was already authorized).
* **Evidence:** Confirmed — pinned as current behaviour in the Batch W specs.
* **Reason for deferral:** user decision 2026-10-20 — keep the timing in the migration; all-or-nothing save is a
  separate approved change.
* **Recommended fix:** assign warehouse ids only after the user saves, in one transaction.
* **Regression tests:** the two pinned cases (validation failure, refused role change) then expect no new
  assignments.
* **Review milestone:** after Modular Monolith completion.

## BUG-009 — Laundry dashboard may pick an inactive laundry branch

* **Source:** TD-P11-2 (§26.4). **Discovered:** 2026-10-19. **Status:** Deferred.
* **Domain / files:** Inventory & Purchasing (Laundry) — `app/controllers/laundry/dashboard_controller.rb:13`
  (`branch_type_laundry.first`).
* **Observed:** no `active` filter and no order on the laundry-branch lookup.
* **Expected vs actual:** the dashboard should use the active laundry branch the reports use; it may pick an inactive
  one, so the dashboard can disagree with the report.
* **Impact:** confusing balances on the dashboard only.
* **Evidence:** Confirmed by code.
* **Reason for deferral:** low impact, unrelated to the current pilot.
* **Recommended fix:** the same active, deterministic lookup as the reports.
* **Regression tests:** an inactive laundry branch created first is not the one shown.
* **Review milestone:** after Pilot 12.

## BUG-010 — Bulk payment could mark a request paid without an Advance

* **Source:** §36 limits. **Discovered:** 2026-10-20. **Status:** Deferred.
* **Domain / files:** Workforce — `app/services/requests/bulk_payment_service.rb` (one outer transaction),
  `app/services/requests/approver.rb` (`#pay` rescues `RecordInvalid` inside the joined transaction).
* **Observed (code):** if `Advance.create!` raised `RecordInvalid` after the request's `update!` to paid, `#pay` would
  rescue it inside the batch transaction, which then commits the request as paid with no Advance (reported skipped).
* **Expected vs actual:** a payment is atomic; this path would break it.
* **Impact:** a paid request with no payroll deduction.
* **Evidence:** Suspected, theoretical — unreachable today (a valid salary advance always yields a valid Advance).
* **Reason for deferral:** unreachable; becomes relevant only if Advance gains validations.
* **Recommended fix:** a savepoint per bulk item (`requires_new` in `#pay`'s transaction).
* **Regression tests:** an Advance validation failure in a batch leaves that request approved.
* **Review milestone:** after Modular Monolith completion.

## BUG-011 — `stock_issue_import_spec` intermittent WebDriver failure in CI

* **Source:** TD-P12-1 (§27.2). **Discovered:** 2026-10-20. **Status:** Deferred.
* **Domain / files:** test infrastructure — `spec/system/inventory/stock_issue_import_spec.rb:54`, `:88` and `:118`.
* **Observed:** two CI `system-test` runs on `main` failed with `Selenium::WebDriver::Error::UnknownError` ("Node with
  given id does not belong to the document"); the next run passed.
* **Expected vs actual:** deterministic system tests; intermittent failure, cause unknown.
* **Impact:** unreliable CI signal.
* **Evidence:** Confirmed failures in CI runs 39206655135 and 39365893468; root cause not identified. Not labelled
  flaky.
  * 2026-10-22: the same signature on PR branches that don't touch the import flow. PR #66, run 39765240358
    (attempt 1), failed at `:118` ("Arabic RTL: the upload page and mapping step render right-to-left"). PR #62, run
    39765149279 (attempt 1), failed at `:54`. Each had the same `UnknownError` ("Node with given id does not belong to the
    document"), and `:118` failed through `Capybara::Selenium::Node#visible?` / `ChromeNode#visible?`, like `:88` and
    `:54` in the runs above. Root cause still not identified; status unchanged.
  * 2026-10-22, test-only fixes merged: PR #72 (`a67086e`, merge commit `60c858a`) waits for the mapping step before
    the RTL check; PR #73 (`68c87e1`, merge commit `4c35dfb`) waits for the destination URL after each import submit.
    PR #71 (`f6e9134`) recorded the occurrences above. From #73's merge to 2026-10-25, 34 completed CI `system-test`
    jobs passed (4 cancelled; the one re-run's first attempt passed it too) — too short a record to establish
    stability, so the status stays Deferred.
* **Reason for deferral:** not touched by the migration; needs its own investigation.
* **Recommended fix:** investigate the element lookup / Turbo re-render timing in the import flow.
* **Regression tests:** the spec itself, stable across repeated CI runs.
* **Review milestone:** after Pilot 12.

## BUG-012 — Expenses table scrolls by 2 px at 1440 px with the macOS system font (was: `expenses_index_responsive_spec.rb:121` fails locally by 1 px)

* **Source:** TD-P12-2 (§27.2). **Discovered:** 2026-10-20. **Status:** **Resolved** by `b6ac0c9` (merged into
  `main` in PR #63, merge commit `3a6233e`; narrower widths: BUG-019, open).
* **Domain / files:** test infrastructure — `spec/system/finance/expenses_index_responsive_spec.rb:121` (assertion at
  line 128).
* **Observed:** `.expense-list__table` `scrollWidth - clientWidth` was 2 (expected ≤ 1) in one local full-suite run; CI
  passed on the same commit.
* **Expected vs actual:** the compact table fits at 1440 px; locally it overflowed by 1 px once.
* **Impact:** local test noise only.
* **Evidence:** Confirmed once locally; a browser / font difference is a hypothesis, not verified. Not labelled flaky.
* **Reason for deferral:** not touched by the migration.
* **Recommended fix:** reproduce locally and compare fonts / browser version with CI.
* **Regression tests:** the spec itself, passing locally and in CI.
* **Review milestone:** after Pilot 12.
* **Investigation (2026-10-22) — cause established; not flaky, not a test defect:**
  * *Reproduction:* `expenses_index_responsive_spec.rb[1:5]` ("EN LTR @ 1440px: compact table fits") fails 3 / 3 in
    isolation on a macOS workstation (HeadlessChrome 155, device scale factor 1, viewport 1440 × 1000 by CDP emulation)
    and identically on unchanged `main` `ec8ae59`: `.expense-list__table` `scrollWidth − clientWidth` = 2. Every other
    example of the file (AR @ 1440, all card widths) passes.
  * *Measurement* (scratch CDP diagnostic, same data): the table text renders in **San Francisco** (`.SFNS-Regular` /
    `-Bold`, from `--font: -apple-system, …`). The wrapper is `offsetWidth` 976 / `clientWidth` 974 (1 px border each
    side); the auto-layout table's columns need **975.94 px** (reference 124.56, branch 100, category 100, amount
    145.72, status 164.19, payment 143.47, creator 98.63, actions 99.38 — notes folded at this width), so it overflows by
    ~2 px. With the same page forced to **Arial** (the metrics of Liberation Sans, which CI's `ubuntu-latest` falls back
    to — it has none of `-apple-system`, `BlinkMacSystemFont`, `Segoe UI`, `Roboto`), the table is exactly **974 px**:
    no overflow. CI therefore passes and macOS does not.
  * *Classification:* a **real layout defect** for users whose system font is San Francisco (Chrome / Safari on macOS)
    at a 1440 px viewport in English with this kind of data — a 2 px horizontal scroll inside the table. The assertion
    is correct (it encodes the documented "compact table fits" rule of the stylesheet header). Owner: Finance & Sales UI.
  * *Not fixed* (2026-10-22): every fix changes the table for all users and is a UX choice — e.g. let the status badge
    wrap in table mode (the pattern the payment-source badge already uses), trim the outer cell padding, or fold one
    more column below a wider container breakpoint — and no CI test can prove it (CI cannot render San Francisco).
    Needs a product / UX decision; a font-independent regression check would need a bundled web font or a slack
    margin in the layout.
* **Resolution (2026-10-22, owner decision: let the status badge wrap in table mode):** `.expense-list__status .badge
  { white-space: normal; }` in table mode, `nowrap` in cards — the payment-source badge pattern, without its max-width
  or line-height. With automatic table layout a two-word label ("PENDING APPROVAL" / "بانتظار الاعتماد") usually takes
  two lines; measured, no row grows (rows are already tall from stacked / clamped cells) and the label stays complete
  and unclipped. Overflow at forced list widths, San Francisco / Arial: 976px 2 → 0 / 0 → 0, 940px 38 → 0 / 21 → 0.
  Regression examples in `expenses_index_responsive_spec.rb` (a 940px list fits in EN and AR — this fails before the
  fix with CI-like Arial metrics too, so CI proves it; the wrapped label's readability; cards unchanged). The original
  1440px assertion is unchanged and passes on macOS. Narrower table-mode widths: BUG-019.

## BUG-013 — Attendance can be created / edited in a finalized payroll month

* **Source:** new (observed during the 2026-10-21 risk review). **Discovered:** 2026-10-21. **Status:** Open.
* **Domain / files:** Attendance & Payroll — `app/services/attendance/manual_entry_service.rb`,
  `app/services/attendance/adjustment_service.rb` (no locked-period refusal; payroll recalculation skipped when the
  period is not editable).
* **Observed:** single manual entry and attendance edit succeed in a finalized / paid month, while deletion
  (`RecordDeleter`), device punches and punch corrections are refused there.
* **Expected vs actual:** a consistent rule for locked months; today attendance and the finalized payroll can diverge.
* **Impact:** attendance no longer matches finalized payroll; no payroll change.
* **Evidence:** Improvement — pinned as intended in `spec/services/attendance/adjustment_service_spec.rb:299-311`
  ("attendance edit is independent of payroll lock"); not a defect until a product decision says otherwise.
* **Reason for deferral:** product decision required.
* **Recommended fix:** decide whether locked months refuse manual create / edit (like delete) or keep allowing them.
* **Regression tests:** depend on the decision (update the pinned adjustment examples accordingly).
* **Review milestone:** product decision.

## BUG-014 — Laundry consumption report: branch picker and report scope resolve differently

* **Source:** new (found while fixing BUG-001). **Discovered:** 2026-10-21. **Status:** Open (triaged 2026-10-22,
  `next-pilot-selection.md` §47: needs a scope-rule decision).
* **Domain / files:** Inventory & Purchasing (Laundry) — `app/controllers/laundry/reports/branch_consumption_controller.rb`
  (`@branches = assignable_branches`, the filter picker) vs `#allowed_branch_ids` (the report data);
  `app/controllers/laundry/base_controller.rb` (`#assignable_branches`).
* **Observed (code):** the picker resolves branches from the `view_towel_balances` scope (default) with
  `include_shift_assignments: true`; the report data uses the `view_laundry_consumption_reports` scope without shift
  assignments (the resolution it already used for explicit filters before BUG-001).
* **Expected vs actual:** the picker should offer exactly the branches the report can show; it can list a branch whose
  results are then clamped away (the report shows the viewer's first allowed branch instead), or omit a branch the
  report would show. Open scope question, not a defect claim: a shift-assigned (non-manager) viewer with a `branch`
  scope gets an empty report, while the laundry policies count shift assignments.
* **Classification:** usability / filter-consistency issue — **not a data leak**: the report data itself is scoped
  (BUG-001); the picker only lists branch names.
* **Impact:** confusing or misleading filter choices for scoped viewers.
* **Evidence:** Confirmed by code; not reported by users.
* **Reason for deferral / prioritization:** Low — no access-control or financial impact, so not critical under the
  policy; fixing it needs a scope-rule decision (should the report scope count shift assignments, like the laundry
  policies?) and was outside BUG-001.
* **Recommended fix:** decide the rule, then derive both the picker and the report from the same resolution.
* **Regression tests:** a viewer whose two permissions resolve differently sees the same branches in the picker and the
  report; the decided shift-assignment case.
* **Review milestone:** scope-rule decision.

## BUG-018 — Date-relative specs compute UTC dates; 24 examples fail every day 21:00–24:00 UTC

*(Placed before BUG-015 so this record does not collide with the BUG-017 entry PR #61 appends.)*

* **Source:** new (final migration gate, `next-pilot-selection.md` §48 on the migration stack). **Discovered:**
  2026-10-22. **Status:** **Resolved** by `48240b7` (merged into `main` in PR #62, merge commit `2c27f85`).
* **Domain / files:** test suite — `spec/requests/dashboard_spec.rb`, `spec/services/payroll/auto_generator_spec.rb`,
  `spec/requests/api/v1/attendance_spec.rb`, `spec/system/finance/custody_own_balance_responsive_spec.rb`.
* **Observed:** a full run from 23:40 to 00:04 UTC failed 24 examples (dashboard 4, auto generator 6, attendance API 2,
  own custody ledger 12) that pass at other times.
* **Cause:** the specs computed "today" from the UTC calendar (`Date.current`, the `:for_yesterday` factory trait's
  `Date.yesterday`, `1.day.from_now` / `1.day.ago`, `created_at.to_date` in the test's UTC zone) while the application
  correctly uses the business day (`BusinessDay`, `Payroll::AutoGenerator#today_in_tz`, the request's business
  `Time.zone`). For the factory's Asia/Riyadh (UTC+3) business they disagree every day from 21:00 to 24:00 UTC.
* **Evidence:** reproduced on unchanged `main` with a scratch clock harness (`travel_to` 2026-10-22 22:30 UTC → exactly
  the 24 IDs fail; at 12:00 UTC none of them).
* **Fix:** the four specs compute dates the way the application does (business day / business timezone); no
  expectation weakened, no application change. New `spec/requests/business_day_boundary_spec.rb` (8) pins the
  business-day behaviour of the four paths at fixed instants either side of business midnight (planted UTC-day
  behaviour fails it: 5 and 3 failures).
* **Regression tests:** the four specs pass under the harness at 2026-10-22 20:59:30Z, 21:00:30Z, 22:30Z, 12:00Z and
  2026-10-31 22:30Z (month boundary), and with the real clock; the boundary spec.
* **Review milestone:** — (resolved).

## BUG-019 — English expenses table still overflows at list widths of ~860–900px

*(Placed before BUG-015, like BUG-018, to keep clear of the BUG-017 entry.)*

* **Source:** new (BUG-012 investigation, 2026-10-22). **Status:** Open.
* **Domain / files:** Finance & Sales UI — `app/assets/stylesheets/application.css` (EXPENSES INDEX: table mode from a
  list width of 860px), `app/views/finance/expenses/index.html.erb`.
* **Observed (measured with forced list widths, English; Arabic never overflows):** before the BUG-012 fix, San
  Francisco / Arial: 940px 38 / 21px, 900px 78 / 61px, 880px 98 / 81px, 860px 118 / 101px. After it: 940px 0 / 0,
  900px 18 / 2px, 880px 38 / 22px, 860px 58 / 42px. The list is ~976px at a 1440px viewport, so ~860–900px corresponds
  to viewports of roughly 1324–1364px.
* **Expected vs actual:** the stylesheet's rule is that table mode fits without horizontal scrolling from 860px of list
  width; English needs more there.
* **Impact:** a horizontally scrolling table on mid-size desktop screens in English. No data or behaviour impact.
* **Evidence:** Confirmed (measured); the existing spec checks table mode only at 1440px.
* **Recommended fix (needs a UX decision):** raise the English card / table threshold, fold one more column into a
  stacked cell between 860 and ~940px (as the notes column already folds), or let another long label wrap; add a table
  example at a list width just above 860px.
* **Review milestone:** product / UX decision.

## BUG-015 — Goods receipt void racing approval may overwrite a decided approval status

* **Source:** new (Batch S M0 inventory, `docs/architecture/inventory-finance-goods-receipt-payments-baseline-failures.txt`). **Discovered:** 2026-10-21. **Status:** **Resolved**
  (2026-10-21) by the separately approved fix `3f16e92` (merged into `main` with Batch S in PR #60, merge commit
  `ec8ae59`): `GoodsReceiptVoider#call` locks and reloads the receipt (`@receipt.lock!`) first inside its transaction.
  Was: recorded as suspected at Batch S M0, then reproduced at M1.
* **Domain / files:** Inventory & Purchasing — `app/services/inventory/goods_receipt_voider.rb` (`#call`,
  `#void_unconfirmed!`, `#cancel_undecided_approval!`), against `app/services/inventory/goods_receipt_approval.rb`
  (`#approve!`, `receipt.with_lock`).
* **Observed (code):** the voider takes no explicit lock on the receipt; it checks `voided?` and reads
  `approval_status` from an unlocked load. Its first `update!` waits on the approval's row lock, then
  `cancel_undecided_approval!` uses the stale in-memory `pending_approval` and writes `approval_status: "cancelled"`.
* **Expected vs actual (suspected):** a decided approval is kept as history (the voider's own comment); if the void
  commits after a concurrent approval, the receipt could read voided + cancelled although it was approved. Its
  `reverse_all` runs after the approval committed and reverses the new payment, so the money balances.
* **Impact:** approval history / status integrity; the void audit records a false `pending_approval → cancelled`
  transition for an approved receipt.
* **Evidence:** reproduced deterministically by
  `spec/characterization/inventory_purchasing/goods_receipt_payments_concurrency_spec.rb` ("approval first, void
  second"; two connections, queue handshake, no sleeps) under seeds 20261006, 12345, 98765 and CI=1: the approval
  commits (`approve` audit `pending_approval → approved`, one 250.00 custody settlement); the void, which waited on the
  receipt row, then writes `approval_status: "cancelled"` and audits `void` with `approval_status
  ["pending_approval", "cancelled"]` — a transition that never happened. Money balances: the payment is reversed with a
  custody credit and the cached balance equals the ledger (1,000.00). The example asserts the safe invariant (status
  kept as `approved`) and therefore failed until fixed.
* **Resolution evidence:** with the lock the void waits on the receipt row `FOR UPDATE`, reloads it after the approval
  commits and keeps `approved` (it voids the receipt and reverses the payment, audit `void` without an approval
  change); the same example passes unchanged under seeds 20261006, 12345, 98765 and CI=1. Lock order for every
  goods-receipt path is now receipt first (approval, confirmation, later settlement, single reversal, void).
* **Reason for deferral / prioritization (at M0):** not shown to occur; Batch S is a behaviour-preserving refactor (a
  lock is a behaviour change needing its own approval). Superseded by the reproduction and the approved fix.
* **Recommended fix:** lock the receipt (`@receipt.lock!`, reloading it) at the start of the void transaction and
  re-check `voided?` / `approval_status` under the lock — the order the other goods-receipt paths use.
* **Regression tests:** two-connection approve vs void in both orders: the receipt ends either approved-then-voided with
  its approval status kept, or voided with the approval refused.
* **Review milestone (at M0):** after Batch S — closed by the fix.

## BUG-016 — Concurrent voids of a confirmed goods receipt may reverse its stock twice

* **Source:** new (Batch S M0). **Discovered:** 2026-10-21. **Status:** **Resolved** (2026-10-21) by the
  BUG-015 fix `3f16e92` (same receipt row lock; PR #60). Was: suspected at Batch S M0, then reproduced.
* **Domain / files:** Inventory & Purchasing — `app/services/inventory/goods_receipt_voider.rb`,
  `app/services/inventory/document_voider.rb` (`#call`).
* **Observed (code):** `DocumentVoider` checks `voided?` on an unlocked load and inserts the reversal
  `inventory_movements` before its `update!`; nothing locks the receipt first. Two concurrent voids could both pass the
  guard and both commit their reversal movements (the second `update!` waits, then succeeds).
* **Expected vs actual (suspected):** one stock reversal per receipt; possibly two, with a second `void` audit and an
  overwritten `voided_at`. Settlements are not affected: `reverse_all` reads only unreversed originals and the unique
  index on `reverses_settlement_id` blocks a second reversal.
* **Impact:** stock quantities and moving-average cost of the receipt's products.
* **Evidence:** reproduced on the unchanged code by `spec/services/inventory/goods_receipt_void_concurrency_spec.rb`
  (two connections, queue handshake, no sleeps): both voids succeeded — a confirmed 10-unit receipt got two stock
  reversals (on-hand 0 → **−10**), two `void` audits and an overwritten `voided_by`; settlements and custody were
  already single (500 / −500, balance 1,000). With the receipt row lock the second void waits, reloads the receipt and
  is refused (`has already been voided`): one reversal, on-hand 0, average cost 0, one audit — both examples
  (confirmed and approved-unconfirmed) pass under seeds 20261006, 12345, 98765 and CI=1. `DocumentVoider` itself is
  unchanged; the receipt is locked by its caller, `GoodsReceiptVoider` (stock issues, stock transfers and stock adjustments,
  which call `DocumentVoider` directly from their controllers, were not examined — follow-up work).
* **Reason for deferral / prioritization (at M0):** not shown to occur; outside the payment boundary of Batch S.
  Superseded by the reproduction and the BUG-015 fix.
* **Recommended fix:** lock the document row before the `voided?` guard in `DocumentVoider` (and in the goods-receipt
  voider), so the second void sees it voided and is refused.
* **Regression tests:** two-connection double void of a confirmed receipt → one set of reversal movements, the second
  void refused with `already_voided`.
* **Review milestone (at M0):** after Batch S — closed by the fix.

## BUG-017 — Concurrent voids of a stock issue, transfer or adjustment duplicate its stock reversal

* **Source:** new (follow-up of BUG-016, read-only investigation 2026-10-21). **Discovered:** 2026-10-21. **Status:**
  **Resolved** (2026-10-22) by `6c2a20e` (PR #61, merge commit `ca4b43d`): `Inventory::DocumentVoider#call` opens its
  transaction first and locks and reloads the document (`@document.lock!`) before its guards.
* **Domain / files:** Inventory & Purchasing — `app/services/inventory/document_voider.rb` (`#call`), called by
  `Inventory::StockIssuesController#void`, `Inventory::StockTransfersController#void`,
  `Inventory::StockAdjustmentsController#void` (each on a `policy_scope(...).find` copy) and `GoodsReceiptVoider`.
* **Observed (code, before the fix):** the `voided?`, reason and stock-availability guards ran on an unlocked copy
  before the transaction; the reversal `inventory_movements` were inserted before the void `update!`, which was the
  only statement that waited on the row; `inventory_movements` has no per-document uniqueness to stop a second set.
* **Expected vs actual:** one reversal per document, the second void refused as already voided. Reproduced on the
  unchanged code (two connections, the first void paused inside its transaction): both voids succeeded — a stock issue
  of 4 returned 8 (stock 14 instead of 10), a transfer of 6 was reversed twice (Main 16 / Branch **−6**, past the
  availability guard), an adjustment of −3 returned 6 (13 instead of 10); every time two reversal sets and
  `voided_by` / `void_reason` overwritten by the second void.
* **Impact:** stock quantities (including negative stock) and, through `ProductCostRecalculator`, moving-average cost.
* **Evidence:** `spec/services/inventory/document_voider_concurrency_spec.rb` (3 examples: stock issue, transfer,
  adjustment) — fails on the unchanged code (the lock neutralized in memory: the same duplicates and −6) and passes
  with the fix under seeds 20261006, 12345, 98765 and CI=1: the second void waits on the document row, then is refused
  (`already_voided`), one reversal set, stock restored once, the first voider kept.
* **Fix:** the transaction opens first; `@document.lock!` reloads the row under the lock; the existing guards (same
  order, same messages) run on it and a refusal leaves the block writing nothing; then the reversal movements, the void
  metadata and the cost recompute, as before. `GoodsReceiptVoider` (which locks the receipt first, BUG-015) re-locks
  the same row harmlessly.
* **Not in scope:** stock-document voids still write no audit row (a separate product decision); a void racing a
  confirmation or edit of the same document was not investigated.
* **Regression tests:** the concurrency spec above; `document_voider_spec.rb` (sequential guards) unchanged and passing.
* **Review milestone:** — (resolved).

## BUG-020 — Admin dashboard shows staff, requests and payroll periods outside the viewer's scope

* **Source:** A1 (architecture / API-readiness audit, 2026-10-25). **Discovered:** 2026-10-25. **Status:** **Resolved**
  by `60d851b` "fix: scope admin dashboard data to the viewer's policy scopes (BUG-020)" (2026-10-25; merged into
  `main` in PR #76, merge commit `9be4145`): the dashboard reads through the existing policy scopes. Was
  **Escalated** — critical under the policy (cross-branch exposure).
* **Domain / files:** Reporting — `app/controllers/admin/dashboard_controller.rb` (`#index`),
  `app/views/admin/dashboard/index.html.erb`; gate `Admin::BaseController#require_admin_access!`.
* **Observed (code, before the fix):** the gate admits any one of 13 permissions, six of them scopable
  (`view_employees`, `manage_employees`, `view_attendance`, `manage_attendance`, `view_payroll`,
  `manage_salary_profiles`; the branch-manager role holds three). `#index` then read `business.users`,
  `EmployeeRequest.for_business(...)` and `PayrollPeriod.where(branch: business.branches)` with no policy scope.
* **Expected vs actual:** a viewer sees what `admin/users#index` (`UserPolicy::Scope`), the requests list
  (`EmployeeRequestPolicy::Scope`) and `payroll_periods#index` (`PayrollPeriodPolicy::Scope`) show them; instead a
  branch manager saw every employee's name, role and status, the business-wide headcount and pending-request count,
  and branch-tagged payroll periods of other branches — drafts included, also for viewers without
  `view_draft_payroll`. Same business only; no money figures; period links led to scoped pages (404).
* **Impact:** cross-branch disclosure of staff identity / role / status and payroll-period existence and status. The
  payroll part is limited to legacy branch-tagged periods (new periods carry no branch); production data not checked.
* **Evidence:** `spec/requests/admin/dashboard_spec.rb` — on the unchanged code 10 of 12 examples fail (another
  branch's employee and finalized period shown, counts 3 instead of 2, draft shown without draft access); with the fix
  12 / 0.
* **Fix:** `#index` uses `policy_scope(User)` for the list and headcount (owner still excluded from the count),
  `policy_scope(EmployeeRequest)` for the pending count, and `policy_scope(PayrollPeriod)` intersected with the
  existing branch-tagged selection. Owner and business-scoped viewers unchanged; the branch and active-shift counts
  (business configuration) unchanged; no route, view, policy or gate change.
* **Not in scope:** the gate still admits non-scopable admin permissions (they now see only their own data);
  controller-wide Pundit enforcement (audit S5); the payroll section not listing current (branch-less) periods (a
  feature decision).
* **Regression tests:** `spec/requests/admin/dashboard_spec.rb` (12: branch manager with the hierarchy default and with
  an explicit branch scope, business-scoped viewer without draft access, owner, `manage_devices`-only viewer, other
  business, non-admin redirect, parity with the employee list).
* **Review milestone:** — (resolved).

## BUG-021 — Deposit Verification "Missing" tab compares statement dates with the UTC date of `deposited_at`

* **Source:** new (DR #335 bank-matching investigation, branch `fix/dr-bank-matching-defects`). **Discovered:**
  2026-10-27. **Status:** Open.
* **Domain / files:** Finance & Sales — `app/controllers/finance/deposit_verifications_controller.rb`
  (`#missing_deposits_scope`, `DATE(till_deposits.deposited_at) BETWEEN ? AND ?`).
* **Observed:** `deposited_at` is a `timestamp without time zone` holding UTC, so `DATE(...)` yields the **UTC**
  calendar date, while statement dates and everything else in deposit verification (the matching engine,
  `DailyReconciliation#bank_statement_covers_deposits?`, the page's own `from`/`to` filters) use the business
  timezone.
* **Expected vs actual:** an unmatched deposit is "missing" when a completed statement covers its local deposit date.
  For an Asia/Riyadh (UTC+3) business, a deposit at 00:23 local on 10 Oct (21:23 UTC on 9 Oct) is **not** listed
  under a statement covering 10 Oct, and **is** listed under a statement covering only 9 Oct.
* **Impact:** around business midnight (00:00–03:00 local for UTC+3; after-midnight deposits are common) the Missing
  tab hides genuinely missing deposits and shows deposits whose day the statement does not cover. Display only — no
  record is written from this list; matching itself is unaffected.
* **Evidence:** Confirmed — a scratch request spec on the unchanged code: stored `2026-10-09 21:23 UTC`, local date
  2026-10-10, `DATE()` = 2026-10-09; Missing tab `false` for a 10 Oct statement, `true` for a 9 Oct statement.
* **Reason for deferral:** outside the DR bank-matching fix (scope kept to the three agreed defects).
* **Recommended fix:** compare in the business timezone — e.g. `DATE(till_deposits.deposited_at AT TIME ZONE 'UTC'
  AT TIME ZONE :tz)`, or turn each statement range into a `deposited_at` time window built with
  `business.timezone_object` (as `MatchingEngine#load_deposits` now does).
* **Regression tests:** a request spec for the Missing tab with a deposit just after local midnight, statements
  covering the local day and the UTC day, at fixed instants either side of business midnight.
* **Review milestone:** next finance fix.

## BUG-022 — Deposit Verification has no tab or count for bank lines needing re-verification

* **Source:** new (bank-statement deletion / matching review, branch `fix/bank-statement-deletion-releases-matches`).
  **Discovered:** 2026-10-27. **Status:** Deferred.
* **Domain / files:** Finance & Sales — `app/controllers/finance/deposit_verifications_controller.rb`
  (`#load_needs_review_transactions`, `#build_stats`: `needs_manual_review` only).
* **Observed:** a linked line in `needs_reverification` on an active statement (its deposit changed after matching)
  appears in no Deposit Verification transaction tab, and the header counts include it only in the imported total.
* **Expected vs actual:** financial state needing action is surfaced where reviewers work; today these lines surface
  on the DR page (badge, exception row, "Review bank match"), the statement page (count and status filter) and the
  deposit's own Deposit Verification badge — not as a Deposit Verification line list or count.
* **Impact:** visibility only — a reviewer working only from the transaction tabs can miss them; matching, totals and
  the DR status already treat them as unconfirmed.
* **Evidence:** Improvement — code review.
* **Reason for deferral:** kept out of the deletion / matching fix to avoid changing the Needs review tab that bulk
  ignore also uses.
* **Recommended fix:** list `needs_reverification` with `needs_manual_review` in the Needs review tab and its count.
  Keep `BULK_IGNORE_TABS["needs_review"]` at `needs_manual_review` (these lines are linked, so never bulk-ignorable).
* **Regression tests:** a request spec: the line is listed and counted under Needs review, and its bulk-ignore
  checkbox stays disabled.
* **Review milestone:** next finance fix.

## BUG-023 — `auto_generator_spec.rb` fails all 11 examples on days 29–31 of the month (business timezone)

* **Source:** new (CI failure on PR #85, a documentation-only change). **Discovered:** 2026-10-29. **Status:**
  **Resolved** by `d3261b4` (merged into `main` in PR #86, merge commit `b88ec03`).
* **Domain / files:** test suite — `spec/services/payroll/auto_generator_spec.rb`; validation in
  `app/models/business.rb` (`payroll_auto_generate_day`, 1–28).
* **Observed:** CI run 40805819874 (2026-10-29 02:21 UTC, 29 October in Asia/Riyadh): 10,062 examples, 11 failures —
  every example in the spec, each `ActiveRecord::RecordInvalid: Payroll auto generate day must be less than or equal
  to 28` from the `let(:business)` factory call. The same suite passed on `main` the day before (run 40722956476).
* **Cause:** the spec sets `payroll_auto_generate_day` to today's day of month in the business timezone, so on the
  29th–31st the business record itself is invalid. BUG-018's fix (`48240b7`) moved the spec to the business
  timezone but kept the real clock; none of its clock points fell on the 29th–31st in Riyadh.
* **Not the cause:** the PostgreSQL errors in the job's "Stop containers" output are the database server log of
  expected negative-path examples (unique and foreign-key violations, lock timeouts, BUG-003's `actor_id = -1`
  audit failures); their counts by type are identical in the green run 40722956476.
* **Fix:** the spec pins the clock (`around` + `travel_to`, 2026-09-15 09:00 UTC = 12:00 in Riyadh). All 11
  examples and their assertions are unchanged; no application change.
* **Regression tests:** the spec itself. With an outer fixed clock (scratch harness), the old spec fails 11 / 11 at
  2026-10-29 02:21Z, 2026-10-30 21:30Z and 2026-10-31 20:59Z and passes at 2026-11-15 12:00Z, 2026-11-28 20:59Z and
  2026-12-31 21:00Z; the fixed spec passes 11 / 0 at all six.
* **Review milestone:** — (resolved).

## BUG-024 — Concurrency spec cleanup can find a worker connection still in use, skip truncation and cascade

* **Source:** new (CI run 40813098019 on PR #85, a documentation-only change). **Discovered:** 2026-10-29.
  **Status:** **Resolved** by PR #98 (merge `3e0402cd`, 2026-11-02; commits `5c88303`, `4b8d2e2`, `f54279f`,
  `97bca28`, `f4420ac`) — reconciled 2026-12-08. Cause established in PR #98: worker threads kept a permanent
  connection lease (`Model.connection` inside `with_connection`), invisible to `pool.stat[:busy]` until the pool reaper
  briefly reset it, which a one-shot check reported as "still checked out". Fix: `with_connection(
  prevent_permanent_checkout: true)` at every worker site; `spec/support/concurrency_connection_check.rb` reports a
  leaked lease as a failure but still truncates (no cascade), and re-checks a live session for up to 2 s with full
  diagnostics before skipping; `spec/test_infrastructure/{worker_connection_lifecycle,concurrency_connection_check}_spec.rb`.
  PR #98 left this entry Open until CI history confirmed the fix. **CI history (checked 2026-12-08):** of the 312
  `CI` runs created since 2026-11-02 (217 passed, 95 failed), none of the 95 failed runs' failed-job logs contains
  "truncation SKIPPED", "still leased by exited" or "worker connection(s) still"; the four occurrences below all
  predate the fix.
* **Domain / files:** test suite — the two-connection concurrency harness (empty-database guard, worker threads on
  their own connections, truncation in `after`). On `main` `9e850b4` the cleanup that raises "truncation SKIPPED"
  exists in eight spec files: `spec/characterization/inventory_purchasing/{purchase_request_advance_concurrency,
  goods_receipt_payments_concurrency}_spec.rb`, `spec/services/attendance/punch_period_lock_spec.rb`,
  `spec/services/finance/bank_statements/match_concurrency_spec.rb`,
  `spec/services/inventory/{document_voider_concurrency,goods_receipt_void_concurrency}_spec.rb`,
  `spec/services/organization_access/branch_lifecycle_concurrency_spec.rb` and
  `spec/services/requests/advance_payment_concurrency_spec.rb`; also the guard in
  `spec/support/non_transactional_database.rb`.
* **Observed (facts):** in run 40813098019 (`test` job, its own PostgreSQL service container, one RSpec process) the
  example "two confirmations: the second waits on the request row, then is refused — custody is debited once"
  failed only in its `after` hook: "concurrency cleanup: 1 worker connection(s) still checked out; 1 other database
  session(s) still active or in a transaction — truncation SKIPPED". No worker thread survived shutdown and none
  raised; both worker results had been awaited. The rows it committed stayed in the test database, and 50 examples
  in 14 spec files failed after it: 30 refused at the empty-database guard (the same spec's next two examples and
  six other non-transactional specs, among them BUG-003's `audit_loggable_commit_path_spec.rb`); 19 in Purchase
  Request specs failed count or `sole` expectations on the leftover rows. That run also had BUG-023's 11 failures,
  because it tested the stale merge `922cec0`.
* **Not shown:** the cause. The cascade affected only the CI test database; nothing indicates an application defect.
  The failure did not recur in runs 40805819874, 40722956476, 40812521136 or 40813934325. A local run on
  2026-10-28 had a similar unreproduced failure in `spec/services/finance/bank_statements/match_concurrency_spec.rb:392`
  whose cleanup was skipped (BUG-003 *Verification*); that it has the same cause is a hypothesis.
* **Occurrences in CI (from the `test` job logs; each on an unrelated change):**

  | # | Run / attempt | PR, head | Example whose cleanup was skipped | Cleanup message | Later failures | Rerun |
  |---|---|---|---|---|---|---|
  | 1 | 40813098019 / 1 (2026-10-29) | #85, `edc8d47` | `purchase_request_advance_concurrency_spec.rb` — "two confirmations: the second waits on the request row, then is refused — custody is debited once" | 1 worker connection still checked out; 1 other session active or in a transaction | 50 in 14 files (see *Observed*) | not rerun |
  | 2 | 41032431369 / 1 (2026-10-30) | #92, `5211c5f` | `match_concurrency_spec.rb:470` — "manual match commits first: a concurrent bulk ignore of that line refuses the whole batch" | 2 worker connections still checked out; 1 other session active or in a transaction | 19 in 7 files (two more in the same file; `till_deposit_recorder_spec.rb`, `branch_lifecycle_concurrency_spec.rb`, `document_voider_concurrency_spec.rb`, `goods_receipt_void_concurrency_spec.rb`, `adjustment_review_period_lock_spec.rb`, `till_deposit_voider_spec.rb`); the run's 21st failure was BUG-035 | attempt 2 passed (10,292 examples, 0 failures) |
  | 3 | 41175458489 / 1 (2026-10-31) | #95, `cd18ec8` | `advance_payment_concurrency_spec.rb:180` — "single vs single: the second payment waits for the row lock, then is refused" | 2 worker connections still checked out (no other session reported) | 11: nine later examples of the same file and `punch_correction_period_lock_spec.rb:240` refused at their empty-database guards; `bulk_payment_service_spec.rb:131` counted the leftover request's pay audit | attempt 2 had no BUG-024 failure (it failed one example on BUG-035, not yet fixed on that branch) |
  | 4 | 41184004854 / 1 (2026-10-31) | #93, `13be459` | `advance_payment_concurrency_spec.rb:280` — "opposite-order batches: ascending-id locking makes the second wait on r1 holding nothing — no deadlock (F-A7)" | 2 worker connections still checked out; 1 other session active or in a transaction | 9: six later examples of the same file, `bulk_payment_service_spec.rb:131` and `:145`, `punch_correction_period_lock_spec.rb:240` | attempt 2 passed (10,292 examples, 0 failures) |

  In every occurrence the example itself had passed and failed only in its `after` cleanup; the later failures came
  from the rows it left behind (empty-database guards refusing to run, or count / audit expectations seeing extra
  rows). Three of the eight harness copies have failed this way, so the shared cleanup approach is the likelier
  source than any one spec — a hypothesis, not a finding.
* **Priority (reviewed 2026-10-31):** kept **Medium**. The register uses High for stock, payroll, data-loss or
  access impact; this issue affects only the CI test database and is safe by design. It has, however, failed four CI runs in three
  days (2026-10-29 – 10-31) and, with BUG-035 / 036 / 037 resolved, is the only known remaining source of
  intermittent CI failures, so it should be the next test-suite fix.
* **Hypotheses (unverified):** a worker's connection is returned to the pool, or its backend session finishes,
  slightly after the thread's result is available; or a connection leased inside a worker is kept past
  `with_connection`. The cleanup checks once, without a retry or details of the remaining session.
* **Impact:** an intermittent red CI run with a misleading cascade; safe by design (truncation is skipped rather than
  run while another session may still write).
* **Recommended next step:** improve worker-connection cleanup and diagnostics in the shared harness — explicitly
  release each worker's connection, re-check the pool and `pg_stat_activity` for a short bounded period before
  reporting, and print the remaining session's pid, state, `xact_start` and query when cleanup is skipped.
* **Regression tests:** to define with the fix; the concurrency specs must still refuse to truncate while another
  session is active.
* **Review milestone:** — (resolved).

## BUG-025 — Inventory documents accept another business's warehouses and products (owner / unassigned users)

* **Source:** IP-1 (SaaS architecture audit Phase 1, 2026-10-29). **Discovered:** 2026-10-29. **Status:**
  **Resolved** by `45c3693` (tests `ca37afe`) — merged into `main` in PR #87, merge commit `d108918c` (2026-10-30;
  reconciled 2026-12-08). Verified on `main` `1a16acc2`: both commits are ancestors of `main`, and the regression specs
  `spec/requests/security/inventory_cross_business_references_spec.rb` and
  `spec/models/inventory_cross_business_guards_spec.rb` are present and run in CI. Rows written before the guards
  were not audited (BUG-027 existing-data checks). Was **Escalated** — critical under the policy (cross-business
  writes to the stock ledger and valuation; cross-business disclosure).
* **Domain / files:** Inventory & Purchasing — `app/controllers/inventory/{stock_transfers,stock_adjustments,stock_counts,goods_receipts,stock_issues}_controller.rb`,
  `Inventory::BaseController#ensure_warehouses_accessible!`, `User#inventory_warehouse_ids`,
  `Inventory::StockTransferPoster`, `Inventory::AdjustmentPoster`, `Inventory::StockLevels#in_warehouse`.
* **Observed (before the fix):** warehouse and line-product ids are taken from form params. The only check,
  `ensure_warehouses_accessible!`, returns early when `inventory_warehouse_ids` is `nil` — the business owner and
  any user with no warehouse assignment. No model or policy checked that the warehouse (transfer, adjustment, count,
  goods receipt, stock issue) or the line product (transfer, adjustment, count, goods receipt) belonged to the
  document's business. Stock sums are keyed by product and warehouse only.
* **Expected vs actual:** a reference to another business's warehouse or product is refused with nothing written;
  instead the documents were accepted (302) and posted. As business A's owner: a transfer out of business B's
  warehouse lowered B's on-hand (4321 → 4316); an opening-balance adjustment on B's product re-averaged B's cost
  (7.00 → 8.1466); drafts referencing B's warehouse or product were created for counts, goods receipts and stock
  issues (to be posted into B's ledger on approval); and the transfer / adjustment availability checks, which run
  before validation, put B's on-hand quantity in the refusal message.
* **Impact:** only reachable with a second business in the database (production is single-business as far as
  known); a blocker for any multi-business deployment. Restricted users (with warehouse assignments) were not
  affected — `WarehouseAssignment` is guarded to the user's business.
* **Evidence:** `spec/requests/security/inventory_cross_business_references_spec.rb` — on the unchanged code 22 of
  52 examples fail (11 per actor: owner and a manager with no warehouse assignment); with the fix 52 / 0.
* **Fix (`45c3693`):** a new `other_business` validation type (`activerecord.errors.messages.other_business`,
  EN + AR) used by: warehouse guards on `StockTransfer` (source and destination), `StockAdjustment`, `StockCount`,
  `GoodsReceipt`, `StockIssue`; product guards on `StockTransferItem`, `StockAdjustmentItem`, `StockCountItem`,
  `GoodsReceiptItem` (`StockIssueItem` already had one); a source-warehouse guard on `PurchaseRequestItem` (it
  pre-fills the receipt's warehouse); and an `InventoryMovement` backstop on create (product and warehouse must
  belong to the row's business). The guards run when the reference is written (`will_save_change_to_*?`).
  `StockTransferPoster` and `AdjustmentPoster` refuse `other_business` errors **before** their availability checks,
  so no other business's on-hand is read or reported. `StockCountsController#preload_products` skips the on-hand
  snapshot for another business's warehouse (it read that warehouse's ledger before validation refused the session —
  shown by a failing example, nothing rendered) — the only controller change. No policy, route or schema change.
* **Verification (2026-10-29, seed 20261006 unless noted):** the two IP-1 specs 69 / 0; inventory, security,
  laundry, IP characterization, all policies, finance services and finance requests 4412 / 0;
  `spec/architecture` 420 / 0; RuboCop clean on changed files; `git diff --check` clean. Full suite: see BUG-026
  *Verification* (one run covers both fixes).
* **Not in scope / remaining:** `StockIssueImportBatch` (its warehouse is resolved through the business-scoped
  `accessible_warehouses`); existing rows were **not audited** — a document written before the guards that names
  another business's warehouse cannot be posted (the `InventoryMovement` backstop refuses it, pinned by a spec), but
  voiding such a document is refused the same way and would need a data repair; the other models with unguarded
  business-owned foreign keys are BUG-027.
* **Regression tests:** `spec/requests/security/inventory_cross_business_references_spec.rb` (54: both actors, every
  document, no disclosure, no read of the other warehouse's stock), `spec/models/inventory_cross_business_guards_spec.rb`
  (15: each guard, the movement backstop, the goods-receipt poster path and a pre-existing draft, positive
  same-business controls).
* **Review milestone:** — (resolved, PR #87).

## BUG-026 — Deleting a branch hard-deletes its attendance, device punches and legacy payroll periods

* **Source:** OA-6 (SaaS architecture audit Phase 1, 2026-10-29). **Discovered:** 2026-10-29. **Status:**
  **Resolved** by `bc47ad7` + `b82c6b8` (characterization `5e7b0c1`) — merged into `main` in PR #87, merge commit
  `d108918c` (2026-10-30; reconciled 2026-12-08). Verified on `main` `1a16acc2`: `Branch` declares
  `shift_assignments`, `attendance_records` and `payroll_periods` as `dependent: :restrict_with_error`;
  `OrganizationAccess::{Deactivate,Reactivate,Delete}Branch` exist; `spec/models/branch_deletion_constraints_spec.rb`
  and `spec/characterization/organization_access/branch_deletion_spec.rb` are present and run in CI. Production was
  not checked for branches deleted with their history before the fix. Was **Escalated** (irreversible data loss).
* **Domain / files:** Organization & Access — `app/controllers/admin/branches_controller.rb#destroy`,
  `app/models/branch.rb` (`has_many :attendance_records, dependent: :destroy`, `has_many :payroll_periods,
  dependent: :destroy`, `has_many :shift_assignments, dependent: :nullify`); cascades through
  `AttendanceRecord` (`attendance_adjustments`, `biometric_punch_logs`) and `PayrollPeriod` (`payroll_entries` →
  `payroll_line_items`, branch reviews, obligation deductions, snapshots). `BranchPolicy#destroy?` =
  `can?(:manage_branches)`.
* **Observed (characterization, unchanged code):**
  * a branch whose history is attendance records and device punches (no manager correction, no financial record)
    is deleted: its attendance records and raw `biometric_punch_logs` are hard-deleted, its shift assignments keep
    their rows but lose `branch_id` (set to NULL), and no audit entry is written;
  * a legacy branch-linked payroll period is hard-deleted with its entries and line items — **including a finalized
    period**;
  * an attendance record with a manager correction cannot be destroyed (`AttendanceAdjustment` aborts destroy), so the
    branch delete silently fails and everything is kept; the same with an expense (`restrict_with_error`); in both
    cases the controller ignores the result and still shows "Branch removed.";
  * a table that references the branch by foreign key only (e.g. a daily reconciliation) makes the database refuse
    the delete (`ActiveRecord::InvalidForeignKey`, rolled back); through the controller this is an unrescued error
    (not exercised by request).
* **Expected (per CLAUDE.md "audit-first", "never delete historical data"):** branch history is never hard-deleted;
  the outcome shown to the user matches what happened; the action is audited.
* **Impact:** irreversible loss of attendance, device-punch and payroll history for a branch deleted before it had
  corrections or financial records (e.g. a laundry / HQ / newly opened branch); loss of historical branch attribution
  on shift assignments; misleading success messages. Production data not checked.
* **Evidence:** `spec/characterization/organization_access/branch_deletion_spec.rb` as committed in `5e7b0c1`
  (10 / 0 pinning the unchanged behaviour); turned into regression examples by `bc47ad7`.
* **Decisions (owner, 2026-10-29):** prefer deactivation over deletion (`branches.active`); no historical record is
  reassigned, nulled or deleted; a business always keeps at least one active branch (safe under concurrency);
  permanent deletion only for a branch with no history, decided by the data model; successful deactivation,
  reactivation and deletion are audited, failures are not; the user sees the real outcome; an inactive branch takes
  no new operations where that breaks the rules, while its history stays visible. Added 2026-10-29: a branch cannot
  be deactivated while staff assignments there are still in effect (current or upcoming); ended assignments do not
  block, and deactivation never ends or reassigns anyone (ledger `next-pilot-selection.md` §50).
* **Fix (`bc47ad7`):**
  * `Branch` — `attendance_records`, `payroll_periods`, `shift_assignments` are `restrict_with_error` (were `destroy`,
    `destroy`, `nullify`). Pinned with the foreign-key assumptions by `spec/models/branch_deletion_constraints_spec.rb`:
    every branch reference has a foreign key without `ON DELETE`, and `Branch` destroys only configuration
    (`warehouse_supply` — removed 2026-12-02 with the supply links; `Branch` now destroys nothing, and a retained
    `warehouse_branch_supplies` row blocks deletion like any other reference).
  * `OrganizationAccess::DeactivateBranch` / `ReactivateBranch` / `DeleteBranch` — branch loaded by id inside the
    actor's business; reason required for deactivation and deletion (optional for reactivation); business row locked,
    then the branch, so two requests retiring the last two active branches serialize and the second is refused;
    `log_audit!` (fail-closed) for a completed transition only, deletion with a snapshot of the branch. Deletion is
    refused (and rolled back) for restrict errors, `ActiveRecord::InvalidForeignKey`, or lifecycle audit history.
  * `Admin::BranchesController` — `deactivate` / `reactivate` member actions (`manage_branches`, as before);
    `destroy` reports the real result (no false "Branch removed", no error page on a foreign-key refusal); `active` no
    longer editable through the edit form.
  * `ShiftAssignment` — no new assignment at an inactive branch (web, API and template paths); existing ones keep their
    branch and can still be ended.
  * Branch page — Deactivate / Reactivate and Delete permanently with a reason dialog; status read-only in the form;
    EN + AR.
  * The membership boundary spec's classified `Branch has_many :shift_assignments` exception now pins
    `dependent: :restrict_with_error` (the previous `:nullify` wrote into Workforce rows; the reference is unchanged).
  * Active-assignment rule (follow-up commit): `DeactivateBranch` refuses with `:active_assignments` when
    `OrganizationAccess::MembershipProvider.effective_assignments_at?(branch.id, on: business day)` is true — a new
    read-only operation of the existing membership contract, implemented by Workforce (`BranchMembership`).
  * Assignment race and reopening (follow-up commit, ledger `next-pilot-selection.md` §50.4):
    * **Race (reproduced):** `ShiftAssignment#branch_active` read `branches.active` without a lock. A request whose
      validation ran while a deactivation held the branch lock read the last committed value (`true`); its INSERT
      then waited only on the foreign key's `FOR KEY SHARE` lock and went ahead once the deactivation committed — an
      assignment in effect at an inactive branch. Reproduced with two connections (deactivation paused after its
      check, `Shifts::Assigner` on the second connection: deactivation ok, assignment created). An INSERT that ran
      before the deactivation locked the branch was already safe (its `FOR KEY SHARE` lock made the deactivation wait
      and then see the row); the gap was a validation before the deactivation committed and an INSERT after it
      locked the branch.
    * **Fix:** `Branch.active_under_share_lock?(id)` reads `active` with `FOR SHARE`; `ShiftAssignment#branch_active`
      uses it. Validations run inside `save`'s transaction (`ActiveRecord::Transactions#save` wraps validation and
      write), so the shared lock is held through the INSERT / UPDATE and its commit. It conflicts with the
      `FOR UPDATE` lock `DeactivateBranch` takes on the branch: an assignment started during a deactivation waits and
      then reads `false`; a deactivation started during an assignment waits and then sees the committed row (its
      `EXISTS` check is a new statement under READ COMMITTED). Shared locks do not block each other, so assignments
      at one branch still run in parallel. No schema change, no new dependency.
    * **Reopening gap (code reading, now covered):** the guard ran only when `branch_id` changed, so the edit form
      and the API (`effective_to` is editable) could clear or move an end date and bring an assignment at an inactive
      branch back into effect. The guard now also runs when an end date is cleared, or moved later to a date on or
      after the current business day (`branch_inactive_reopen`, EN + AR). Ending, shortening, and correcting an end
      date that stays in the past are still allowed; no assignment is ended, moved or rewritten automatically.
* **Verification (2026-10-29, seed 20261006 unless noted):** the lifecycle, request, schema and regression specs
  59 / 0; the two-connection concurrency spec 2 / 0 (seeds 20261006 and 12345), and it fails when the business-row
  lock is removed (checked by hand, then restored); `spec/architecture` 420 / 0; first full-suite run 10 398
  examples, 4 failures — `branch_spec.rb:8`, `:9` (association matchers pinning `dependent: :destroy`) and
  `laundry_cost_summary_report_guards_spec.rb:70` (created a shift assignment on an already inactive branch), all
  three updated in `bc47ad7`, and `registrations_spec.rb:141`, unrelated (BUG-028). Final full-suite run on the
  committed branch (`b82c6b8`): 10 399 examples, 1 failure — `registrations_spec.rb:141` (BUG-028). After the
  active-assignment rule (`470bfd5`): branch lifecycle, membership contract and OA characterization 294 / 0;
  concurrency 2 / 0; `spec/architecture` 420 / 0; BUG-025 tenant-isolation regression (web + API security, IP-1
  specs, inventory requests / services / models) 1841 / 0; full suite 10 410 examples, 1 failure —
  `registrations_spec.rb:141` (BUG-028, unrelated). RuboCop clean on changed files; `git diff --check` clean.
  After the race and reopening fix: the two-connection spec 4 / 0 — both new orderings (deactivation first,
  assignment first) fail against the previous models (no backend waits on the branch lock) and pass with the fix;
  the five new reopen / extend examples (model, web, API) fail against the previous models; lifecycle, assignment
  model and request, shift templates, template applier / previewer / conflict detector, `spec/services/shifts`, API
  assigner and OA characterization 706 / 0; `spec/architecture` 420 / 0; full suite 10 422 examples, 1 failure —
  `registrations_spec.rb:141` (BUG-028, unrelated). RuboCop clean on changed files; `git diff --check` clean.
* **Follow-ups (not done here):** server-side inactive-branch enforcement for laundry and stock-issue entry points
  is BUG-029; production data was not checked for branches already deleted with their history.
* **Review milestone:** — (resolved, PR #87).

## BUG-027 — Remaining models take business-owned foreign keys without a same-business guard

* **Source:** SaaS architecture audit Phase 1 (IP-2, 2026-10-29), follow-up of BUG-025. **Discovered:** 2026-10-29.
  **Status:** Open.
* **Domain / files:** cross-domain — models that reference business-owned records but have no model-level
  same-business validation (static inventory on `main` `e7dddb5`): `attendance_record`, `bank_dispute`,
  `bank_statement`, `daily_reconciliation`, `deposit_responsibility_transfer`,
  `employee_reconciliation_summary(_amount)`, `laundry_batch_consumption`, `payroll_period`,
  `payroll_period_branch_review`, `penalty_rule`, `pos_transaction`, `product_barcode`,
  `remaining_deposit_balance(_transaction)`, `sales_transaction`, `shift_assignment`, `shift_template_entry`,
  `stock_issue_import_batch` / `_row`, `till_deposit`, `till_handover(_amount)`, `till_refund`, `till_session(_amount)`.
  The inventory documents and lines of that inventory were fixed under BUG-025.
* **Observed:** isolation for these rows relies on the write path (services resolving ids inside the actor's
  business, controller checks such as `ShiftAssignmentsController#assignment_resources_in_business?`). Many are
  written only by services through an already-scoped parent, so this is **not** a confirmed defect per model — each
  param-fed path needs checking. The ~30 one-off `spec/requests/security/*_business_scope_spec.rb` files show the same
  class of defect being fixed one model at a time.
* **Impact:** a path that accepts a foreign id without a scoped lookup would write across businesses (cf. BUG-025).
  Only reachable with a second business.
* **Recommended fix:** triage each model: list its writers, mark those fed by request params, reproduce with a
  two-business spec, then add the same-business guard (the `other_business` validation type from BUG-025) where a
  path is open. Not a blanket change.
* **Regression tests:** to define per path (two similarly shaped businesses).
* **Triage (2026-10-30, `main` `0b6b20c`):** every `*_id` request parameter permitted by a controller (~90), the
  importers and the models above were traced to their writes.
  * **Open paths found and fixed** (each its own entry): shift template entries → template-applied assignments
    (**BUG-031**), remaining-deposit settlement payment method (**BUG-032**), bank statement branch (**BUG-033**),
    laundry batch towel type / operator (**BUG-034**).
  * **Checked and safe** (scoped lookup or model guard): inventory documents incl. the goods-receipt ↔
    purchase-request-item link (transitively, via the product guards); laundry batch consumption; stock-issue
    import row resolution; till deposits, refunds, handover amounts / recipients, depositor and responsibility
    transfers, opening-float editing; bank disputes; custody transactions; remaining-balance reassign; API
    attendance records and punches; manual / CSV attendance; employee requests; `Shifts::Assigner` (API);
    product barcodes (nested under the product); POS and sales importers.
  * **Not traced in depth** (service-written only, no request-fed path found): `employee_reconciliation_summary`,
    `payroll_period_branch_review`, `till_session` and the other till models.
  * **Defence-in-depth (Low, open):** `Finance::OpeningFloatReceiver` reads `PaymentMethod.where(id:)` unscoped; its
    input is already restricted to the business's active methods by `OpeningFloatAmountsEditor`.
* **Existing-data checks (2026-10-30):** read-only queries for rows written before the BUG-029 / BUG-031..034 guards,
  with a safe execution procedure: [`bug-027-existing-data-runbook.md`](bug-027-existing-data-runbook.md). Prepared and
  validated against the schema only — **not run against production**; this entry stays Open until they are run and
  triaged.
* **Review milestone:** before any multi-business use.

## BUG-028 — `registrations_spec.rb` "invitation just inside the 7 days" fails locally when 7 calendar days cross a DST change

* **Source:** new (full-suite run on `fix/inventory-isolation-branch-lifecycle`, 2026-10-29). **Discovered:**
  2026-10-29. **Status:** Resolved — obsolete (2026-11-15). The OA-S6 invitation link was removed by product decision
  (`docs/architecture/organization-access-migration-readiness.md` → "OA-S6 reversal"); `generates_token_for
  :account_claim` and the "invitation just inside the 7 days" example no longer exist, and the rewritten
  `registrations_spec.rb` has no time travel. The record below is kept as history.
* **Domain / files:** test suite — `spec/requests/users/registrations_spec.rb:141`; `User`
  `generates_token_for :account_claim, expires_in: 7.days`.
* **Observed (facts):** the example fails deterministically on 2026-10-29 (local run), with 422 instead of a redirect.
  A probe showed `travel 7.days - 1.minute` moving the clock by 7 days **and 59 minutes** (06:49 → 07:48 UTC), so
  the 7-day token had expired. `Time.zone` is UTC and no application code assigns it; the extra hour is consistent
  with `travel` adding calendar days to the machine's local time across a daylight-saving change (inferred, not
  proven). Unrelated to the branch's changes (no branch, inventory or lifecycle code on that path).
* **Impact:** a red local run for a few days a year in a DST-observing time zone; CI (UTC) unaffected as far as known.
* **Recommended fix:** travel by an absolute duration that does not depend on local calendar days (e.g. from a
  fixed `Time.current` anchor or with `freeze_time` + seconds), as done for BUG-018 / BUG-023.
* **Review milestone:** next test-suite fix.

## BUG-029 — Laundry and stock-issue entry points accept an inactive branch for new operations

* **Source:** PR #87 review (follow-up to BUG-026), 2026-10-29. **Discovered:** 2026-10-29. **Status:**
  **Resolved** by `ce40a61`, `ad5e9dc`, `4d5b442` (restrictions) and `1e6feb3` (deactivation towel warning through a new
  OA contract) — merged into `main` in PR #88, merge commit `d792ffe` (2026-10-30); decisions D1–D6 adopted
  (2026-10-30, see *Decisions*); verified (see *Verification*). Not deployed. *Remaining* items stay open as recorded.
* **Domain / files:** Laundry — `Laundry::TowelTransfersController#create` / `Laundry::TowelTransferCreator`
  (create, dispatch, receive, cancel), `Laundry::TowelAdjustmentsController#create` / `Laundry::TowelAdjuster`;
  Inventory & Purchasing — `Inventory::StockIssuesController#create` (manual stock issue) and
  `#load_import_context` → `Inventory::Imports::StockIssueImporter` (CSV import, runs in the request; no job).
* **Observed (code reading, not reproduced by spec):** each path resolves the branch with
  `current_user.business.branches.find` / `find_by(id:)`, which includes inactive branches, and the models check
  only that the branch is in the same business (`TowelTransfer`, `TowelAdjustment`, `TowelLedgerEntry`,
  `StockIssue`). The selectors list active branches only, so an inactive branch is reachable through a crafted
  request. None of these paths has an API endpoint. Inventory `StockAdjustment` has no branch (warehouse only) and
  is not affected.
* **Expected:** an inactive branch takes no **new** laundry or stock-issue operation; reading history (index, show,
  reports, filters) stays available for inactive branches.
* **Decisions needed before fixing (in-flight documents):**
  1. A towel transfer created or dispatched before the deactivation: may it still be dispatched, received at an
     inactive destination (towels physically in transit), or cancelled (cancel posts compensating entries at the
     inactive branch)?
  2. A draft / pending / approved stock issue for a branch deactivated afterwards: may it still be approved, edited
     or posted (consumption attributed to an inactive branch)?
  3. A towel adjustment or loss record at an inactive branch: refused, or allowed as a closing correction?
  4. Should deactivation itself refuse while such documents are open (as it does for staff assignments)?
* **Decisions (owner, 2026-10-30):**
  * **D1 transfers** — no new transfer if either branch is inactive; a transfer created before the deactivation may be
    dispatched from an inactive source to an active destination, never to an inactive destination; receiving one
    already in transit and cancelling (with its existing reversal) stay allowed.
  * **D2 adjustments** — no correction, loss or damage record at an inactive branch; no closing-correction exception.
  * **D3 stock issues** — refused: creating one at an inactive branch, moving one there, submitting, approving
    (including import-batch completion); allowed: confirming an issue approved before the deactivation, rejecting,
    cancelling, deleting a draft, voiding.
  * **D4** — laundry batch creation is in scope. **D5** — no authorization exception for receiving. **D6** —
    `laundry:reset_test_balances` skips inactive branches.
  * Answer to question 4: deactivation is **not** refused while such documents are open.
* **Fix:** a `branch_inactive` validation type (`activerecord.errors.messages.branch_inactive`, EN + AR) on the
  models, so every caller (controllers, services, import, console) is covered:
  * `TowelTransfer` — both branches must be active whenever a branch reference is written (create, draft edit); the
    destination must be active on the transition to `dispatched` (`TowelTransferCreator#dispatch` rolls back the
    entries it posted). Receive and cancel are unchanged.
  * `TowelAdjustment` — branch active on create (covers `TowelAdjuster#call` and `#record_loss`).
  * `LaundryBatch` — laundry branch active when it is written (create); start / complete / reverse unchanged.
  * `StockIssue` — branch active when it is written (create, edit moving it) and on the transitions to
    `pending_approval` and `approved` (`StockIssueSubmission`, `StockIssueApproval#approve!`, the importer's own
    submission and `StockIssueImportBatchCompleter`). A direct `StockIssueImporter#call` raises
    `ActiveRecord::RecordInvalid` and writes nothing.
  * `Inventory::StockIssuesController#load_import_context` refuses an inactive branch before the file is read, with
    its own message (`inventory.imports.branch_inactive`), for preview and import alike.
  * `laundry:reset_test_balances` — balance snapshot and zeroing iterate active branches only; an in-transit transfer
    whose source is inactive is not cancelled (its reversal would post there); both are listed as skipped.
  * Concurrency: plain reads, no new lock. A write that reads the branch as active just before a deactivation commits
    leaves an open document at a now-inactive branch — the same state as one opened before the deactivation, which
    the decisions allow — so no FOR SHARE read is needed (unlike BUG-026, where deactivation itself depends on the
    absence of the row).
* **Verification (2026-10-30, seed 20261006 unless noted):** the four new spec files 36 / 0, and 21 / 36 fail with the
  implementation stashed (exactly the refusal examples); RuboCop clean on changed files; `git diff --check` clean;
  `bin/rails zeitwerk:check` clean. Broader run: see the PR.
* **Regression tests:** `spec/services/laundry/inactive_branch_guards_spec.rb` (15),
  `spec/services/inventory/stock_issue_inactive_branch_spec.rb` (13), `spec/requests/inactive_branch_operations_spec.rb`
  (7), `spec/lib/tasks/laundry_rake_spec.rb` (1).
* **Deactivation warning (owner decision 2026-10-30: a new OA contract, `X-OA-BRANCH-PAGE` not widened):**
  `OrganizationAccess::BranchDeactivationNotices` (`notices_for(branch:)` → domain-neutral `Notice` / `Line` data,
  raises `NotRegistered` without a provider, like the other OA contracts) is implemented by
  `Laundry::BranchDeactivationNotice` and wired in `config/initializers/branch_deactivation_notices.rb`. The branch
  page asks once while the branch is active; the deactivation dialog lists the lines as information that does not
  prevent deactivation. Shown: ledger clean / dirty / damaged per towel type (non-zero, as recorded — disposed and lost
  are write-off buckets and are left out), transfers dispatched from / to the branch, batches in progress. Drafts have
  no ledger effect and are not counted. A fixed number of read queries (no query per towel type or document). Tests:
  `spec/services/organization_access/branch_deactivation_notices_spec.rb` (6),
  `spec/services/laundry/branch_deactivation_notice_spec.rb` (8, including a fixed query count), three examples in
  `spec/requests/admin/branch_lifecycle_spec.rb`, `spec/architecture/organization_access_deactivation_notice_boundary_spec.rb` (4).
* **Follow-up (2026-11-03, cross-branch biometric attendance, branch `feat/cross-branch-biometric-attendance`):**
  * The contract is **multi-provider** (owner approval 2026-11-03; `Notice` / `Line` unchanged):
    `register(*providers)` sets the complete ordered list, replacing the previous one (reload-safe, never appends;
    an empty list, a duplicate or a provider without `notices_for` is refused and the registered list kept);
    `providers` replaces `provider`; `notices_for` concatenates every provider's notices in registration order. The
    composition root registers `Laundry::BranchDeactivationNotice`, then `Attendance::BranchDeactivationNotice`.
  * The Attendance & Payroll provider lists the biometric devices registered to the branch (`biometric_devices.branch_id`,
    new): names, inactive devices marked, and the count. After deactivation, punches from those devices are logged as
    `rejected_branch_inactive` and not applied to attendance; the notice says so. Read-only: devices are never moved
    or unassigned, and deactivation is never blocked. Laundry's notice is unchanged and shown first.
  * The boundary spec's rules 1 and 3 now also cover Attendance & Payroll (the branch page names no device
    constant or table; each implementation is named only by itself and the composition root).
  * Tests: `spec/services/organization_access/branch_deactivation_notices_spec.rb` (9),
    `spec/services/attendance/branch_deactivation_notice_spec.rb` (6), four more examples in
    `spec/requests/admin/branch_lifecycle_spec.rb`, `spec/architecture/organization_access_deactivation_notice_boundary_spec.rb` (5).
* **Remaining:**
  * A refused import-batch completion shows the existing generic `inventory.imports.complete_failed` message, not the
    inactive-branch reason.
  * Closing corrections at an inactive branch (D2) are a possible future enhancement: they would need an explicit
    permission, a mandatory reason and defined balance-correction rules.
  * Towels at an inactive branch stay in the ledger; once the branch is inactive the Towel Balances dashboard (active
    branches only) no longer lists them — the deactivation warning is the mitigation, and the notice (unlike the
    dashboard) still reports an inactive branch. Receipt shortfalls are not shown (they are in no balance).
  * The stock-issue importer's `issued_on: Date.current` (not the business day) is a separate defect, not part of this
    fix.
* **D3 revised — stock issues follow the WAREHOUSE status (owner decision 2026-11-24; branch
  `feature/multi-unit-packaging`, uncommitted, specs not run):** Stock Issues are now authorized by warehouse access
  (`Inventory::IssueWarehouseReach`) and have no consuming branch; `stock_issues.branch_id` is only cost attribution
  derived from the warehouse (a branch warehouse → its branch; a central warehouse → none, Unallocated). The
  stock-issue half of D3 is therefore replaced; the laundry decisions (D1, D2, D4–D6) are unchanged.
  * Removed: the `StockIssue` `branch_active` validation, the branch presence requirement, and the import's
    inactive-branch refusal (`inventory.imports.branch_inactive`). A branch's status no longer gates any Stock Issue
    or Quick Issue operation.
  * The warehouse decides: an **inactive warehouse** takes no new issue (draft, import, Quick Issue) and no
    confirmation — re-checked under the warehouse row lock (`IssueWarehouseReach#verify_under_lock`, FOR SHARE) and
    by `RequiresActiveWarehouse`, which also keeps refusing submission and approval from an inactive warehouse.
    Rejecting, cancelling and deleting a draft stay available.
  * **Void** reverses into the exact original warehouse (`StockIssue#reversal_entries` → the issue's own warehouse,
    never redirected); the ledger guard accepts reversal movements into an inactive warehouse, as before.
  * Historical issues and their movements, branch attribution and audit history are kept exactly as recorded.
  * Tests: `spec/services/inventory/stock_issue_inactive_branch_spec.rb` (rewritten: an inactive branch no longer
    gates; inactive-warehouse refusals; void into the original warehouse), `spec/requests/inactive_branch_operations_spec.rb`
    (stock-issue part rewritten), `spec/services/inventory/stock_issue_warehouse_authorization_spec.rb`.
* **Review milestone:** — (resolved).

## BUG-030 — Imported stock issues (and product-import opening balances) are dated with the UTC calendar date, not the business day

* **Source:** side finding of the BUG-029 audit (2026-10-29), verified against `main` `d108918` (2026-10-30).
  **Discovered:** 2026-10-29. **Status:** Open — **registered for follow-up only, not fixed**; deliberately kept out of
  BUG-029 (PR #88).
* **Domain / files:** Inventory & Purchasing —
  `app/services/inventory/imports/stock_issue_importer.rb:102` (`issued_on: Date.current`);
  `app/services/inventory/imports/product_importer.rb:159` (opening-balance `StockAdjustment`, `adjusted_on: Date.current`).
* **Observed (code, `main` `d108918`):**
  * `config.time_zone` is not set (`config/application.rb:24` is commented out), so `Date.current` is the **UTC**
    calendar date. `BusinessDay.current(context: business)` (`app/lib/business_day.rb`) uses the business's
    `timezone` (default `"UTC"`) and `business_day_start_hour` (default `6`, `db/schema.rb:346`/`351`).
  * The stock-issue CSV import has no date column or field: `issued_on` is always the importer's `Date.current`. The
    issue is not posted at import (it goes to approval); on confirmation `StockIssuePoster` copies `issued_on` into
    `InventoryMovement.occurred_on` (`stock_issue_poster.rb:88`), so the movement carries the import's calendar date
    whenever it is confirmed.
  * The product importer posts its opening-balance adjustment immediately; `AdjustmentPoster` copies `adjusted_on`
    into `occurred_on` (`adjustment_poster.rb:104`). Same root cause, a second occurrence — recorded here, not as a
    separate bug.
  * Inventory reports bound periods by the business day: `Inventory::Reports::Period` ("from the business day
    (BusinessDay), never Date.today"); `DocumentVoider` dates reversals by `BusinessDay`; `ConsumptionLedger` and the
    finance laundry cost summary filter on `occurred_on` / `issued_on`.
  * The two dates differ in predictable windows. With the **defaults** (UTC, start hour 6) every day from 00:00 to
    06:00 UTC: at 2026-10-31 02:00 UTC `Date.current` is 10-31, the business day is 10-30. With Africa/Cairo, start
    hour 6, at 2026-11-01 01:00 UTC: 11-01 vs **10-31** (a month boundary). With Africa/Cairo, start hour 0, at
    2026-10-31 22:30 UTC: 10-31 vs **11-01**. (Computed with the `BusinessDay.work_date_for` formula outside the app.)
  * The manual stock-issue form also defaults to `Date.current` (`stock_issues_controller.rb:80`), but the date is a
    visible, editable field — not part of this bug.
  * No spec covers the imported date: `stock_issue_importer_spec.rb` and `product_importer_spec.rb` neither assert
    `issued_on` / `adjusted_on` nor travel in time.
* **Impact:** an issue (or opening balance) imported in such a window is dated one day off the business day, so its
  inventory movement falls in a different day — at a month end, a different month — of date-sensitive reports (a
  "today" report omits it; monthly consumption and laundry cost shift). An imported issue's date can only be corrected
  by editing it, which returns it to draft and revokes approval. Production business time zones and start hours were
  **not** checked.
* **Recommended fix:** default the imported date to `BusinessDay.current(context: @business)` in both importers (the
  business day is the intended default — the stock-issue import exposes no date). Leave the manual form defaults and
  other inventory form defaults to a separate decision; no repository-wide date refactor.
* **Regression test:** travel to a moment where `Date.current` differs from `BusinessDay.current(context: business)`
  (e.g. 02:00 UTC for a UTC business with start hour 6); import, approve and confirm a stock issue and assert that
  `issued_on` and the posted movement's `occurred_on` both equal the business day; likewise `adjusted_on` and the
  opening-balance movement for the product importer. A control example at a moment where the two dates agree.
* **Review milestone:** next Inventory & Purchasing fix.

## BUG-031 — Shift templates and template-applied assignments accept another business's shift or rule profile

* **Source:** BUG-027 triage (2026-10-30). **Discovered:** 2026-10-30. **Status:** **Resolved** by `857506e` — merged
  into `main` in PR #90, merge commit `87d13c2` (2026-10-30); verified (see *Verification*). Not deployed. Rows
  written before the guard were not checked (read-only checks pending, see BUG-027).
* **Domain / files:** Workforce — `Admin::ShiftTemplatesController#template_params` (nested
  `entries_attributes[shift_id, shift_rule_profile_id]`), `ShiftTemplateEntry`, `Scheduling::TemplateApplier`,
  `ShiftAssignment`.
* **Observed (reproduced in a rolled-back transaction):** a template entry saved with another business's shift, and
  applying the template created a `ShiftAssignment` with that shift. The web form
  (`ShiftAssignmentsController#assignment_resources_in_business?`) and the API (`Shifts::Assigner`) check
  business; the template path checked neither. Template creation needs only `assign_shifts`.
* **Impact:** `Attendance::PenaltyCalculator` reads the assignment's shift penalty rules and `Payroll::EntryCalculator`
  uses it — another business's shift times / penalty rules would drive this business's deductions.
* **Fix:** `ShiftTemplateEntry` — shift and rule profile must belong to the template's business (`other_business`),
  checked when either is written; `ShiftAssignment` — backstop on every write path: employee, shift and rule profile
  must belong to the branch's business, checked when any of those references (or the branch) is written. Test data:
  the `shift_assignment` / `attendance_record` factories follow an explicitly given user / branch / shift, and the
  `shift_template_entry` factory uses the template's business (they used to mix businesses silently).
* **Verification (2026-10-30, seed 20261006):** new `spec/models/shift_template_business_guards_spec.rb` (9) and
  `spec/requests/security/shift_template_business_scope_spec.rb` (4); every spec using the shift / attendance
  factories plus scheduling, shifts, attendance, payroll, API v1, security, characterization and architecture
  specs: 4949 examples, 0 failures. read-only checks for rows written before the guard are in the PR description (not run against production).
* **Review milestone:** — (resolved).

## BUG-032 — Remaining-deposit settlement writes a foreign, inactive or missing payment method into the append-only ledger

* **Source:** BUG-027 triage (2026-10-30). **Discovered:** 2026-10-30. **Status:** **Resolved** by `c866b64` — merged
  into `main` in PR #90, merge commit `87d13c2` (2026-10-30); verified. Not deployed. Rows written before the guard
  were not checked (read-only checks pending, see BUG-027).
* **Domain / files:** Finance & Sales — `Finance::RemainingDepositBalancesController#settle`,
  `Finance::RemainingDepositBalanceSettler`, `RemainingDepositBalanceTransaction`.
* **Observed (reproduced):** the settle action passed `params[:payment_method_id]` through unchecked: a settlement row
  was written with another business's payment method (its name then shown on the balance page); an inactive one was
  accepted; a non-existent id raised `ActiveRecord::InvalidForeignKey` (unrescued, a 500).
* **Impact:** ledger rows are append-only and cannot be corrected; cross-business name disclosure.
* **Fix:** the settler refuses a payment method that is not an active one of the balance's business
  (`remaining_deposit_balances.errors.invalid_payment_method`, EN + AR) before anything is written — as
  `TillDepositRecorder` / `TillRefundCreator` check; blank stays allowed. `RemainingDepositBalanceTransaction`
  refuses another business's payment method on create (backstop). Bulk settle already resolved the method among the
  business's active ones and is unchanged.
* **Verification (2026-10-30, seed 20261006):** new `spec/services/finance/remaining_deposit_balance_payment_method_spec.rb`
  (7) and `spec/requests/finance/remaining_deposit_balance_payment_method_spec.rb` (2); `spec/services/finance`,
  `spec/requests/finance`, `spec/policies`: 2228 examples, 0 failures. read-only checks for rows written before the guard are in the PR description (not run against production).
* **Review milestone:** — (resolved).

## BUG-033 — Bank statement import accepts another business's branch, and an out-of-scope branch of the same business

* **Source:** BUG-027 triage (2026-10-30). **Discovered:** 2026-10-30. **Status:** **Resolved** by `5631e9e` (refusal
  message clarified in `3107eb8`) — merged into `main` in PR #90, merge commit `87d13c2` (2026-10-30); verified. Not
  deployed. Rows written before the guard were not checked (read-only checks pending, see BUG-027).
* **Domain / files:** Finance & Sales — `Finance::BankStatementsController#create` / `#new`, `BankStatement`.
* **Observed (reproduced):** a statement saved for another business's branch (its name then shown on the statements
  pages); `BankStatementPolicy#create?` checks only the permission and the branch list was limited in the form only,
  so a branch-scoped importer could import for any branch of the business by crafting the request.
* **Fix:** `BankStatement` — the branch must belong to the statement's business (`other_business`, every write path;
  no branch stays allowed). The controller refuses a same-business branch outside the importer's
  `import_bank_statement` branch scope before reading the file (`finance.bank_statements.errors.branch_outside_scope`,
  EN + AR). The importable branches are resolved from that permission's configured scope
  (`BranchScope#for_scope`, as `filter_by_branch_scope` does) and the upload form lists exactly those — it used
  `assignable_branches`, which ignores the configured scope, so a business-wide importer who manages no branch now
  sees every branch (behaviour change, noted in the PR). The statements index filter is unchanged.
* **Verification (2026-10-30, seed 20261006):** new `spec/requests/security/bank_statement_branch_scope_spec.rb` (7);
  3 / 5 of its original examples fail on the unchanged code (the refusals); bank-statement request specs 29 / 0;
  `spec/requests/finance`, `spec/services/finance`, `spec/policies`, `spec/requests/security`: 2761 examples,
  0 failures. read-only checks for rows written before the guard are in the PR description (not run against production).
* **Review milestone:** — (resolved).

## BUG-034 — Laundry batches accept another business's towel type and operator

* **Source:** BUG-027 triage (2026-10-30). **Discovered:** 2026-10-30. **Status:** **Resolved** by `1b25282` — merged
  into `main` in PR #90, merge commit `87d13c2` (2026-10-30); verified. Not deployed. Rows written before the guard
  were not checked (read-only checks pending, see BUG-027).
* **Domain / files:** Inventory & Purchasing (Laundry) — `Laundry::LaundryBatchesController#create`,
  `Laundry::LaundryBatchService.create`, `LaundryBatch`.
* **Observed (reproduced):** a batch saved with another business's towel type and operator; the batch pages showed
  that towel type's name and that user's full name. Starting it was already refused by `TowelLedgerEntry`'s towel
  type guard.
* **Fix:** `LaundryBatch` refuses a towel type or operator of another business (`other_business`) whenever either is
  written; the operator stays optional; towel ledger accounting unchanged.
* **Verification (2026-10-30, seed 20261006):** new `spec/services/laundry/laundry_batch_business_guards_spec.rb` (4)
  and `spec/requests/laundry/laundry_batch_business_scope_spec.rb` (1); `spec/services/laundry`,
  `spec/requests/laundry`, laundry rake and architecture specs: 655 examples, 0 failures. read-only checks for rows written before the guard are in the PR description (not run against production).
* **Review milestone:** — (resolved).

## BUG-035 — `bank_statement_transaction_deleted_statement_spec.rb` fails when the random reviewer name contains an apostrophe

* **Source:** new (CI run 41032431369, attempt 1, on PR #92, a documentation-only change). **Discovered:** 2026-10-30.
  **Status:** **Resolved** by `43bcf03` — merged into `main` in PR #96 (integration of PR #94), merge commit `afed94a`
  (2026-10-31); `main` CI run 41183263864 passed (10,292 examples, 0 failures). Test-only change; nothing to deploy.
* **Domain / files:** test suite — `spec/requests/finance/bank_statement_transaction_deleted_statement_spec.rb:60`
  (example at line 53); names come from `spec/factories/users.rb` (`Faker::Name.first_name` / `last_name`).
* **Observed (facts):** the example failed with `expected "<!DOCTYPE html>…" to include "Courtney O'Conner"`. The
  rendered page did contain the name, HTML-escaped by the view: `Deleted on … by Courtney O&#39;Conner.` (and in the
  sidebar). The assertion compares the raw `reviewer.full_name` with the response body, so it fails whenever Faker
  produces a name with an apostrophe (or `&`, `<`, `>`, `"`). The attempt-2 rerun of the same commit passed (10,292
  examples, 0 failures). The same run's other 20 failures were the BUG-024 cascade, not this issue.
* **Impact:** an intermittent red CI run; the application escapes the name correctly.
* **Recommended fix:** compare against the escaped name, matching the file's own convention (line 57 already uses
  `ERB::Util.html_escape`; `spec/performance/payroll_period_show_query_count_spec.rb:38` does the same for a full
  name): `expect(response.body).to include(ERB::Util.html_escape(reviewer.full_name))`. `CGI.escapeHTML` gives the
  same output (`O&#39;Conner`). Note: the reviewer is also the signed-in user, so the name appears in the sidebar and
  the assertion does not prove the deletion line names them; scoping it to the deletion message would make it
  meaningful (optional, same fix).
* **Regression tests:** run the example with a fixed apostrophe name (e.g. `create(:user, last_name: "O'Conner")`
  for the reviewer) to show it passes.
* **Same pattern elsewhere (reviewed 2026-10-31):** the search `to include(<record>.full_name)` matched 23
  assertions on response bodies or exports under `spec/` — this one and 22 others — and missed one written with two
  names, `spec/requests/security/payroll_entry_view_audit_spec.rb:167`
  (`not_to include(emp_a.full_name, emp_b.full_name)`). All 24 were reviewed individually. **6 are affected by HTML
  escaping** (a Faker name compared, unescaped, with a whole HTML body): this one (positive);
  `payroll_entry_view_audit_spec.rb:175` (positive, can fail the same way); `payroll_entry_view_audit_spec.rb:114`,
  `:167`, `:176` and `spec/requests/inventory/purchase_request_advances_spec.rb:118` (negative, pass vacuously for
  such a name). The other 18 are not affected: they compare parsed CSV or decoded Nokogiri text, or use fixed
  names without an apostrophe.
* **Fix (`43bcf03`, PR #96):** the six affected assertions only; the other 18 were not changed and no wider sweep was
  done.
  * `bank_statement_transaction_deleted_statement_spec.rb`: the reviewer is created with `last_name: "O'Conner"`, so
    the escaping is always exercised. The assertion now parses the page with Nokogiri, requires exactly one deletion
    notice (`[role='status']`) and checks that notice's decoded text includes `"by #{reviewer.full_name}."` — so it
    proves the notice names the reviewer, not merely that the name appears somewhere (it is also in the sidebar).
  * `payroll_entry_view_audit_spec.rb`: `emp_a` / `emp_b` are named `Emp-A O'Neil` / `Emp-B O'Neil`; the assertions
    at old lines 114, 167, 175 and 176 compare `ERB::Util.html_escape(<name>)` with the body, so the negative checks
    now test something.
  * `purchase_request_advances_spec.rb:118`: the negative check compares `ERB::Util.html_escape(without_account.full_name)`.
* **Review milestone:** — (resolved).

## BUG-036 — Salary advance eligibility specs fail on the last day of every month

* **Source:** new (CI runs 41172059334 on PR #93 and 41172079070 on PR #94, both 2026-10-31; neither PR touched this
  code). **Discovered:** 2026-10-31. **Status:** **Resolved** by `62c03f5` and `cd18ec8` — merged into `main` in
  PR #96 (integration of PR #95), merge commit `afed94a` (2026-10-31). Test-only change; nothing to deploy.
* **Domain / files:** test suite — `spec/services/salary/advance_eligibility_calculator_spec.rb`;
  `spec/factories/employee_requests.rb` (`requested_for_date { Date.current + 1.day }`);
  `Salary::AdvanceEligibilityCalculator` counts pending / approved requests only when `requested_for_date` is in
  `current_month_range`.
* **Observed (facts):** on 31 October, `advance_eligibility_calculator_spec.rb:148` ("monthly employee — with a pending
  advance request") and `:158` ("with an approved (not yet paid) advance request") expected outstanding 500 and 600
  and got 0, in both runs. The factory's "tomorrow" was 1 November, outside the current month, so the calculator
  correctly ignored the requests. `main` CI on 30 October had passed.
* **Impact:** every branch's CI fails on the last day of each month; the application behaves as designed. Same kind
  of month-end defect as BUG-023.
* **Fix:** the spec pins the clock with a scoped `around { |ex| travel_to(Time.zone.local(2026, 9, 14, 12, 0, 0)) {
  ex.run } }` in three contexts: "monthly employee" (the failing examples) and "daily employee" (`62c03f5`), and
  "independence from payroll generation/regeneration" (`cd18ec8`), whose twelve this-month attendance days
  (`complete_day_this_month`) would otherwise run past today early in a month. The block form restores the clock
  after each example. No application code changed.
* **Not changed (noted, not registered):** the calculator uses `Date.current`, not `BusinessDay.current`, for its month
  range.
* **Verification:** the two examples passed in later CI runs on 31 October (run 41175458489, both attempts; integration
  run 41182096767; `main` run 41183263864, 10,292 examples, 0 failures).
* **Review milestone:** — (resolved).

## BUG-037 — Check-in hint characterization spec depends on unordered query results

* **Source:** new (CI run 41172079070 on PR #94, 2026-10-31); first noted, unregistered, under BUG-003
  *Verification* (local run, 2026-10-28). **Discovered:** 2026-10-28. **Status:** **Resolved** by `62c03f5` —
  merged into `main` in PR #96 (integration of PR #95), merge commit `afed94a` (2026-10-31). Test-only change.
* **Domain / files:** test suite — `spec/characterization/workforce/request_validation_reads_spec.rb` (the three
  examples of the request form's check-ins hint, `data-punch-order-guard-check-ins-value`, starting at line 530);
  the hint comes from `Payroll::RequestFormReads#recent_check_ins` (`app/services/payroll/request_form_reads.rb`).
* **Observed (facts):** `request_validation_reads_spec.rb:530` failed with the same check-in entries as the recorded
  value in a different order. `recent_check_ins` plucks the user's recent attendance records **without an `ORDER BY`**
  and builds a Hash keyed by work date; the form looks entries up by date, so the application promises no order. The
  examples compared the serialized attribute byte for byte.
* **Impact:** an intermittent red CI run; no application defect.
* **Fix:** a spec helper `check_ins_hash` parses the attribute with Nokogiri (decoding its HTML entities) and
  `JSON.parse`; the three examples ("own form", "on behalf", "422 re-render") compare that Hash with the recorded
  value parsed the same way. The recorded value is unchanged; no application ordering was added or changed.
* **Verification:** the example passed in later CI runs on 31 October (run 41175458489, both attempts; integration run
  41182096767; `main` run 41183263864).
* **Review milestone:** — (resolved).

## BUG-038 — Daily-employee advance limit model spec fails on the 1st–9th of every month

* **Source:** new (CI run 41397083807 on PR #98, 2026-11-02; PR #98 changes no file involved). **Discovered:**
  2026-11-02. **Status:** **Resolved** by `99ba409` — merged into `main` in PR #99, merge commit `87f3ddb`
  (2026-11-02). Test-only change; nothing to deploy.
* **Domain / files:** test suite — `spec/models/employee_request_spec.rb`, `within_advance_limit` → "daily employee"
  (`:432` "is valid when amount is within the available limit"); the limit comes from
  `Salary::AdvanceEligibilityCalculator#complete_days_in_current_cycle`, which counts complete attendance days from the
  1st of the month **up to today** (`for_period(Date.current.beginning_of_month, Date.current)`).
* **Observed (facts):** the context creates complete attendance on the 1st–10th of the *real* current month and
  expects 10 days × 500 × 50 % = 2_500 available. On 2 November only the 1st–2nd count, so CI reported "Amount
  exceeds your available advance limit (500.0 SAR remaining)". Running the file with the clock pinned to the 1st, 2nd
  and 9th fails `:432`; the 10th, 20th, 30th, 28 February and 31 December pass. The sibling example ("2_501 is
  invalid") passes on every date, early in the month for the wrong reason. No other example in the file depends on
  the date.
* **Impact:** every branch's CI fails on the 1st–9th of each month; the application behaves as designed (eligibility
  never anticipates future work). Same kind of defect as BUG-023 and BUG-036; BUG-036 pinned the calculator spec but
  not this model spec.
* **Fix:** the "daily employee" context pins the clock with a scoped `around { travel_to(...) { example.run } }` on
  14 September 2026 (all ten days elapsed), with `let(:today)` overridden in two added contexts: the last day of the
  month (still ten days → 2_500 valid, 2_501 invalid) and the 3rd (only the 1st–3rd count → 750 valid, 751 invalid)
  stay as regression cases. Production logic (`Salary::AdvanceEligibilityCalculator`) was not changed.
* **Not changed (noted, not registered):** as recorded under BUG-036, the calculator uses `Date.current`, not
  `BusinessDay.current`, for its cycle.
* **Verification:** locally, the file passes (69 examples) with the real clock and with every other example pinned to
  the 1st, 2nd, 9th, 10th, 20th, 30th, 28 February and 31 December; related salary / requests / attendance /
  advance specs pass (422 examples). PR #99 CI passed on 2 November (inside the failure window), including `test`,
  after `main` (with PR #100) was merged into the branch (`eb4e4c4`).
* **Review milestone:** — (resolved).

## BUG-039 — Device clocks not moved back at the end of Egypt DST: punches refused or stored one hour late; Nasr City device silent

* **Source:** side finding of the attendance punch-recalculation investigation (Abdelrahman, 2026-10-31), read-only
  queries on the local copy of the production data (last device log received 2026-11-02 09:35 Cairo).
  **Discovered:** 2026-11-02. **Status:** Open — **registered only**; deliberately kept out of the punch-recalculation
  fix. No historical punch has been changed.
* **Domain / files:** Attendance & Payroll — device integration. `app/controllers/api/v1/punches_controller.rb`
  (`PAST_WINDOW = 168.hours`, `FUTURE_SKEW = 5.minutes`), `Attendance::TimestampParser` (`source: :biometric_device`:
  a bare local timestamp is read in the business time zone). Business 2 (`Africa/Cairo`, `business_day_start_hour` 6).
* **Observed:**
  * The devices send bare local timestamps (`raw_payload` `{"employee_id":…, "timestamp":"2026-10-30 13:47:18"}`, no
    offset). Egypt left DST on 2026-10-29 21:00 UTC (00:00 +03:00 → 23:00 +02:00); Rails parses correctly in
    `Africa/Cairo` (+02:00 from then on).
  * **18 punches refused** as `rejected_stale_timestamp`, all on 2026-10-30, all "in the future" by 7–56 minutes —
    the signature of a device clock one hour ahead (a punch made *n* minutes before upload looks 60 − *n* minutes in
    the future):
    * device 1 (صالون جدو - شارع شبرا): 6 — employees 44, 25, 65 (received 00:38) and 59, 30 ×2 (11:06–12:07);
    * device 2 (صالون جدو - مدينة نصر): 1 — employee 40 (punched 13:47, received 12:56);
    * device 3 (صالون جدو - الترعة البولاقية): 11 — employees 20, 28, 24 (00:32), 19 (09:02), 53, 27, 52, 26 (10:02),
      45, 37 (13:02), 32 (14:02).
    No device shows a negative lag (device time ahead of server) on any other day from 2026-10-26 to 2026-11-02.
  * **Accepted punches possibly stored one hour late (suspected):** punches made after the DST switch and received
    before the device's last ahead-of-server upload were accepted whenever they were uploaded more than an hour after
    being made: device 1 — 11 punches (10 employees, 10 records) up to 2026-10-30 12:07; device 2 — 6 punches
    (4 employees, 5 records) up to 12:56; device 3 — 19 punches (14 employees, 19 records) up to 14:02. Each would be
    stored one hour later than it happened (more lateness, less early leave). From the uploads after 13:08 (device 1)
    and 15:02 (device 3) the lag is positive again, consistent with the clocks having been corrected; that is an
    inference, not proof — only the device's own clock history can confirm it.
  * **Device 2 (مدينة نصر) has not uploaded since 2026-10-30 12:56 Cairo.** Its punches since then are not in WorkPulse
    (employee 40's Oct 31 day exists only from mobile punches and a manager correction).
  * **168-hour limit:** the API accepts a punch at most 168 hours after it was made. Device 2's punches from 2026-10-30
    13:00 onward start being refused as `rejected_stale_timestamp` from **2026-11-06 ~13:00 Cairo**, one more each
    hour after that, unless it uploads first. (They would be logged as rejected, not lost silently, but they would not
    reach attendance.)
* **Impact:** wrong lateness / early-leave minutes (and so penalties) for the accepted punches; missing attendance
  for the refused punches and for device 2's backlog; Oct 2026 payroll inputs for those employees.
* **Not done (by decision):** no automatic correction of historical punches — the true clock offset of each
  punch is not provable from the data.
* **Recommended next steps:** (1) get device 2 online and uploading before 2026-11-06; (2) confirm the clock (and
  automatic DST) setting on every device; (3) export each device's own punch log for 2026-10-29 21:00 UTC →
  correction time and compare it with `biometric_punch_logs` to identify the punches that are actually one hour late;
  (4) correct affected days only through the existing manager-correction path (`Attendance::AdjustmentService`, with a
  reason — audited), after (3); (5) consider having the device integration send an explicit UTC offset, so a device
  clock error can no longer be confused with local time (Python stays a reader/normaliser; the rule stays in Rails).
* **Regression tests:** none yet (operational issue; no code change decided).
* **Review milestone:** operations decision, before 2026-11-06.

## BUG-040 — Rule-profile grace / expected hours depend on the attendance source

* **Source:** review of the punch-aggregation fix (2026-11-03). **Discovered:** 2026-11-03. **Status:** Open — the
  fix keeps every source's existing behaviour; the policy is a product decision.
* **Domain / files:** Attendance & Payroll — `ShiftRuleProfile` (on `ShiftAssignment#rule_profile`:
  `late_grace_minutes`, `early_leave_grace_minutes`, `expected_work_hours`, `break_minutes`, overtime);
  `Attendance::TimeCalculator` (`rule_profile:`), `Attendance::DerivedFields`, `Attendance::RecordRecomputer`.
* **Observed (who applies the profile to late / early-leave minutes):**
  * mobile check-in / check-out — yes (`CheckInService` / `CheckOutService`, before the fix; kept by
    `DerivedFields` `mobile_grace: true`, per field: the late grace when the effective check-in is a mobile punch, the
    early-leave grace and expected work hours when the effective check-out is);
  * device punches (`PunchService`) — no; manager edits (`AdjustmentService`) — no (both commented "computed exactly
    as before (no grace profile) so payroll-input minute values are unchanged", from the status-engine change
    `55b47b7`);
  * `RecordRecomputer` — yes, for both fields: manual entries, CSV import, approved / cancelled punch corrections,
    historical backfill, status backfill;
  * overtime (break minutes, overtime enabled) — every path.
  So the same employee, shift and minute can be late 8 minutes from the device and 0 from the phone; and a manager
  edit removes the grace a mobile day had.
* **Impact:** none today (no rule profile exists, 2026-11-02); with the first profile (e.g. a Ramadan schedule)
  late / early-leave penalties would depend on how the employee punched.
* **Recommendation:** treat grace and expected hours as what they are — a rule of the employee's assignment, not of
  the punch source — and apply the profile to every source (the `RecordRecomputer` semantics, already used by most
  admin paths). Decide before the first profile is created, when the change has no historical effect; then switch
  `DerivedFields` to always pass the profile, drop `mobile_grace:`, and update the pinned expectations in
  `punch_recalculation_spec.rb` ("rule-profile grace is preserved per source").
* **Review milestone:** product decision, before the first rule profile.

## BUG-042 — Employee form accepts another business's department

* **Source:** Tenant Isolation Gate, Phase 1 ownership inventory (2026-11-03). **Discovered:** 2026-11-03.
  **Status:** **Resolved** by `22823dc` — merged into `main` in PR #108, merge commit `3482391` (2026-11-03).
  Rows written before the guard are not checked (read-only check pending, see BUG-027).
  (BUG-041 was proposed and dropped during the punch-aggregation review on 2026-11-03 and never registered; the
  number is not reused.)
* **Domain / files:** Organization & Access (employee form) / Workforce (`Department`) —
  `Admin::UsersController#create` / `#update` (`user_params`, `assign_attributes`), `UserPolicy::EMPLOYMENT_ATTRIBUTES`
  (`department_id`), `User` (`belongs_to :department, optional: true`), `Department` (`has_many :users,
  dependent: :nullify`).
* **Observed (reproduced 2026-11-03, `spec/requests/security/user_department_business_scope_spec.rb` on the
  unchanged code):** a user with `manage_employees` (business scope) — and the owner — could create an employee with,
  or move an employee into, another business's department by posting its id: the create saved (user count +1) and the
  update redirected with the change saved; `User` was valid with the foreign department. The form only lists the
  business's own departments; the request was not checked. Only this form writes `users.department_id` (the API,
  registration, password and employee-data-request paths do not set it).
* **Impact:** the other business's department name shows on the employee's pages; the other business's departments
  index counts the employee (`admin/departments/index.html.erb`) and its delete button is hidden while the employee is
  linked; that business's hard delete of the department would clear this business's employee's department (`nullify`).
  A new performance review for the employee copies the department and fails its own business guard. Needs a second
  business on the same installation.
* **Fix:** `User` — the department must belong to the user's business (`other_business` on `department_id`), checked
  when `department_id` is written, like the existing role check (`permission_role_in_same_business`). Clearing the
  department and same-business changes are unchanged; an employee whose department is unchanged keeps saving.
  `department_id` attribute name added in `en` / `ar`.
* **Verification (2026-11-03, seed 20261006):** new `spec/requests/security/user_department_business_scope_spec.rb`
  (6; 4 fail on the unchanged code); user model specs, admin and performance request specs, employee-data-request
  services, `spec/requests/security`, workforce characterization, performance services and `spec/architecture` — all
  0 failures (see the PR).
* **Not checked:** existing rows linking an employee to another business's department. Read-only check, not run
  against production:
  `SELECT u.id, u.business_id, d.business_id FROM users u JOIN departments d ON d.id = u.department_id
  WHERE d.business_id <> u.business_id;` The existing-data audit stays under BUG-027.
* **Review milestone:** — (resolved).

## BUG-043 — Till custody flows resolve the cashier's branch with the UTC calendar date, not the business day

* **Source:** side finding of the historical daily reconciliation lifecycle fix (branch
  `fix/historical-daily-reconciliation-lifecycle`, `4cd7f75`), which fixed the same defect in
  `OpeningFloatsController`. **Discovered:** 2026-11-03. **Status:** Deferred — **not started; registered only**,
  deliberately kept out of that PR's implementation scope.
* **Domain / files:** Finance & Sales (till custody / daily reconciliations) —
  `app/controllers/till_handovers_controller.rb:21` (`#my_shift`: `current_user.effective_branch_on(Date.current)`);
  `app/controllers/till_handovers_controller.rb:353` (`#resolve_branch` fallback, same call);
  `app/controllers/finance/daily_reconciliations_controller.rb:1828` (`#default_branch_filter`, same call).
* **Observed (code, `4cd7f75`):**
  * `config.time_zone` is not set, so `Date.current` is the **UTC** calendar date; `BusinessDay.current(context:
    business)` uses the business's `timezone` and `business_day_start_hour` (see BUG-030 for the mechanics). Example:
    Africa/Cairo (UTC+2 in November), start hour 3 — from 02:00 to 03:00 local the business day is still D while
    `Date.current` is already D+1. For a salon open until 03:00 that is when the day is closed and handed over.
  * `effective_branch_on(date)` resolves the cashier's branch from the `ShiftAssignment`s active on `date`. It only
    differs between D and D+1 when an assignment changes at that boundary (a temporary coverage ending on D, a transfer
    or new assignment starting on D+1).
  * **`#my_shift` (line 21)** — the "My Shift" entry point sends the cashier to their branch's waiting or open DR. With
    the wrong day's branch it shows "no branch" / "no activity", or opens the other branch's DR.
  * **`#resolve_branch` (line 353)** — used by `new` / `create` handover **only when no `daily_reconciliation_id` is
    passed** (the DR show page always passes one). The fallback branch drives `target_reconciliation`
    (`DailyReconciliation.open_for(@branch)`) and the colleague list, so a handover started without an explicit id
    could target the other branch's open DR. Whether the remaining custody checks would then refuse it was not
    verified. Related, same fallback: `colleague_date = target_reconciliation&.business_date || Date.current`
    (line 273) when no target DR resolves.
  * **`#default_branch_filter` (line 1828)** — only the first-visit default of the DR index branch filter (session-sticky
    afterwards, and limited to `@accessible_branches`): a wrong default filter, no data or authorization effect.
  * Not reproduced for these three call sites. The identical pattern in `OpeningFloatsController#set_branch_and_dr`
    was reproduced (the float was left on the wrong branch's DR) and fixed in `4cd7f75`, pinned by
    `spec/requests/opening_floats_spec.rb` ("branch resolved for the business day near rollover").
* **Impact:** in that window, and only with an assignment change at the boundary, a cashier can be routed to the
  wrong branch's reconciliation (`my_shift`) or start a handover against it (`new` / `create` without an explicit id).
  The index default filter is cosmetic. Production business time zones, start hours and boundary assignment changes
  were **not** checked.
* **Recommended fix:** resolve the branch for `BusinessDay.current(context: current_user.business)` at the three call
  sites (and the line-273 fallback), computing the business day once per request as `OpeningFloatsController` now
  does. No repository-wide `Date.current` refactor.
* **Regression test:** as in `opening_floats_spec.rb` — Africa/Cairo, start hour 3, `travel_to` 2026-11-04 00:30 UTC
  (02:30 local, business day 11-03), a cashier assigned to branch A until 11-03 and branch B from 11-04, open / closed
  DRs at both: assert `my_shift` and a `new` / `create` handover without `daily_reconciliation_id` resolve branch A.
  A control example at a moment where both dates agree.
* **Review milestone:** next Finance & Sales till-custody fix.

## BUG-044 — Biometric device administration writes no audit entry

* **Source:** cross-branch biometric attendance review (branch `feat/cross-branch-biometric-attendance`),
  2026-11-03. **Discovered:** 2026-11-03. **Status:** Deferred — not part of that change; recorded so it is not lost.
  (BUG-043 is registered on `fix/historical-daily-reconciliation-lifecycle`, PR #109.)
* **Domain / files:** Attendance & Payroll — `Admin::BiometricDevicesController` (`create`, `update`, `destroy`,
  `regenerate_token`), `BiometricDevice` (`regenerate_token!`). No service object; the controller saves the model
  directly.
* **Observed (code reading):** creating a device, editing it (name, location note, `active`, and since 2026-11-03
  `branch_id`), regenerating its token and deleting it write no `AuditLog` / `log_audit` entry. Who registered a
  device to a branch, moved it, deactivated it or issued a new token — and when — is not recorded anywhere.
* **Expected (CLAUDE.md, audit-first):** each change traceable to a person, a time and a reason — at least create,
  branch change (from → to), activation change, token regeneration and delete.
* **Impact:** limited. Punch attribution survives: every punch log copies the device's branch at receipt
  (`biometric_punch_logs.branch_id`, read-only), so where each punch was made stays traceable after a move. What is
  missing is the configuration history itself — e.g. a device moved to the wrong branch, or a token regenerated
  (which invalidates the physical device), cannot be attributed. Device administration needs `manage_devices`.
* **Recommended fix:** move the four writes into an Attendance & Payroll service (`Result`, device loaded by id inside
  `actor.business`), with `log_audit` per action; branch reassignment and deletion carry a snapshot (old / new branch,
  name) in the metadata. `log_audit!` (fail-closed) for delete, whose entry is the only remaining record (BUG-003
  policy). Optional: a reason on branch reassignment.
* **Regression tests:** one audit entry per action with actor and metadata; reassignment records old and new
  branch; a failed save writes no entry; delete fails closed when the entry cannot be written.
* **Review milestone:** before device administration is granted to more than the owner, or the next change to
  device administration.

## BUG-045 — Draft Regenerate drops entry notes, API-added cash incentives and adjustment line-item review state

* **Source:** Recalculate Payroll verification (branch `feat/payroll-period-recalculation`), 2026-11-04.
  **Discovered:** 2026-11-04. **Status:** Deferred — Regenerate is out of that change's scope; recorded so it is not
  lost. The same losses in the in-place recalculation path (`Payroll::EntryRecalculator`, used by attendance edits,
  salary changes and Recalculate Payroll) are fixed on that branch (`Payroll::EntryCalculator#carried_line_items`).
* **Domain / files:** Attendance & Payroll — `Payroll::Regenerator` → `Payroll::PeriodGenerator` (destroys every
  entry of the draft period, then rebuilds each with `Payroll::EntryCalculator` as a new entry); also
  `Payroll::DraftRegenerator#regenerate_draft` (attendance writes on a draft month).
* **Observed (reproduction, rolled-back test transaction, 2026-11-04):** after a draft Regenerate of an entry with
  notes, an API-added cash incentive of 250 (`Api::V1::PayrollEntriesController#add_bonus`, no `PayrollAdjustment`),
  a pending adjustment's line item and an approved adjustment's line item with reviewer fields:
  `notes` → `nil`; the API incentive row is gone and `total_bonuses` falls from 450 to 200 (net pay drops by 250
  with no record of why); the pending adjustment's line item is gone (the adjustment itself stays pending, so
  Finalize stays blocked, but the entry page no longer shows it); the approved adjustment's line item is recreated
  without `reviewed_by` / `review_notes`. Overtime overrides, deduction waivers and addition cancellations are kept
  (`Payroll::Regenerator` captures them).
* **Expected:** a rebuild changes only calculated figures. Notes, manually entered pay items and review history
  survive regeneration (CLAUDE.md: corrections are append-only; every financial action traceable).
* **Impact:** draft periods only (Regenerate is draft-only, `regenerate_payroll`). The API incentive is the
  financial part: it silently leaves pay. The `pre_regenerate` `PayrollSnapshot` records the before/after totals, so
  the drop is visible in the snapshot diff, but not its cause.
* **Recommended fix:** in `Payroll::Regenerator`, capture the carried items per user before `PeriodGenerator`
  destroys the entries — adjustment line items with their review fields and source-less cash incentives (the rule
  of `EntryCalculator#carried_line_items`) — plus each entry's notes, and re-attach them to the rebuilt entry, the
  same way overrides, waivers and cancellations are already re-applied; or regenerate drafts in place through
  `EntryRecalculator`. Re-total afterwards.
* **Regression tests:** notes, an API incentive (still counted in net pay), pending / rejected / approved adjustment
  line items with their review fields all survive a draft Regenerate and a `DraftRegenerator` run; totals equal
  `recalculate_totals!`.
* **Review milestone:** the next payroll-regeneration change, or before the API incentive endpoint is used on draft
  periods.

## BUG-047 — JSON API declares routes whose actions or controller do not exist

* **Source:** UI/UX and workflow scenario inventory, route baseline (`script/quality/route_inventory.rb`),
  2026-11-13. **Discovered:** 2026-11-13. **Status:** **Resolved** by `1879cfda` "fix(api): route only the actions
  the JSON API serves (BUG-047)" (2026-11-13, on `main`).
* **Domain / files:** `config/routes.rb` (`namespace :api / :v1` — `resources :users`, `resources :shifts`,
  `resources :shift_assignments` without `only:`); `app/controllers/api/v1/shifts_controller.rb` and
  `shift_assignments_controller.rb` define no `new` / `edit`; there is no `Api::V1::UsersController` (only the nested
  salary-profile controller exists).
* **Observed:** the routes are listed by `bin/rails routes`; a request to them raises `ActionNotFound` /
  uninitialized-controller and is answered as not found. Already noted for `/api/v1/users` in the R3.2 manifest.
* **Expected:** the API declares only the actions it serves (`only:`), so the route list is the real contract.
* **Impact:** none on data; misleading for API clients and for the route-based inventory.
* **Recommended fix:** add `only:` to the three resources (keeping the nested salary-profile routes), with a
  routing spec that every API route resolves to a defined action.
* **Resolution:** `config/routes.rb` declares only what exists — `/api/v1/businesses` and `/api/v1/branches`
  removed; `resources :users, only: []` keeps only the nested salary profiles; no `new` / `edit` for shifts and
  shift assignments; the unserved `PATCH /api/v1/employee_requests/:id/pay` removed. `spec/routing/api_routes_resolve_spec.rb`
  fails on any `/api` route without a controller or a public action. No served endpoint changed.

## BUG-048 — Advances on a Purchase Request with several line suppliers are not attributed to a supplier

* **Source:** Purchase Request warehouse/supplier refactor (warehouse moved to the request, supplier moved to each
  line), 2026-11-13. **Discovered:** 2026-11-13. **Status:** Open — the owner decided to keep advances unchanged in
  that change (request-level, applied oldest-first) and to record the open question here.
* **Domain / files:** Inventory & Purchasing / Finance & Sales — `PurchaseRequestAdvance`,
  `Inventory::PurchaseRequestAdvanceRecorder` / `PurchaseRequestAdvanceWorkflow` (audit metadata
  `supplier_id: purchase_request.supplier_id`), `Inventory::PurchaseRequestAdvanceAllocator` (applies unapplied
  confirmed advances oldest-first at Goods Receipt approval), `Finance::PurchaseRequestAdvanceEffects` (custody
  description uses `purchase_request.supplier&.name`, else "No supplier").
* **Observed (code reading):** an advance belongs to the whole request. A request may now buy from several suppliers
  (one Goods Receipt per supplier), so an advance paid to supplier A is applied to whichever receipt is approved first —
  possibly supplier B's. For a new request the request-level supplier is nil, so the advance audit metadata has
  `supplier_id: nil` and the custody transaction description says "No supplier", even when every line names one.
  (Since the funding workflow, also 2026-11-13, a newly recorded advance funds the request's responsible employee's
  custody and pays no supplier — it is never applied to a receipt — so this applies to historical (legacy)
  supplier-payment advances only. See BUG-049.)
* **Expected:** undecided — either advances stay request-level (current behaviour, same as requests without a supplier
  before the refactor), or an advance names the supplier it was paid to and is applied only to that supplier's
  receipts.
* **Impact:** attribution only. Totals stay correct: an advance is never applied twice, never above the receipt value,
  and the request-level capacity rule is unchanged. A per-supplier payable view of advances is not possible.
* **Recommended fix (if supplier-level is chosen):** optional `supplier_id` on `purchase_request_advances` (validated
  against the request's line suppliers), allocator filter by the receipt's supplier (nil-supplier advances keep the
  oldest-first rule), audit metadata and custody description from the advance's supplier.
* **Regression tests:** an advance for A is applied to A's receipt and not to B's; a supplier-less advance keeps
  today's oldest-first behaviour; capacity and reversal rules unchanged.
* **Review milestone:** product decision, before advances are used on multi-supplier requests at scale.

## BUG-049 — Company cash / bank funding of a responsible employee's custody has no company-side ledger entry

* **Source:** Purchase Request responsible employee & advance funding, 2026-11-13. **Discovered:** 2026-11-13.
  **Status:** Open — known limitation; the owner decided to defer a separate Cash Account / Bank Account ledger.
* **Domain / files:** Finance & Sales — `Finance::PurchaseRequestAdvanceEffects#advance_funded` /
  `#advance_funding_reversed`, `CustodyTransaction` types `purchase_advance_funding` /
  `purchase_advance_funding_reversal`; Inventory & Purchasing — `PurchaseRequestAdvance` (source_kind, reference).
* **Observed (code reading):** recording a company cash or company bank transfer advance (which posts its funding
  at once — no confirmation step since 2026-11-14) writes ONE custody row: a
  `purchase_advance_funding` credit on the responsible employee's custody (reversal: a
  `purchase_advance_funding_reversal` debit). No model represents the company's cash box or bank account
  (`GoodsReceiptSettlementRecorder` and `GoodsReceiptApproval` already say so for receipt payments), so no matching
  company-side debit exists anywhere in WorkPulse. The funding method and the bank transfer reference are kept on the
  advance (`source_kind`, `reference`), its audit entries and the custody row's note — nothing claims a company cash /
  bank debit was recorded.
* **Expected:** when a company cash / bank ledger is introduced, each recorded funding (and reversal) posts the
  equal-and-opposite company-side row, linked to the same advance.
* **Impact:** the custody side is complete and auditable (who received how much, from which method and reference,
  recorded by whom, reversed when); company cash / bank balances cannot be derived from WorkPulse. No expense is
  created and no amount is counted twice.
* **Recommended fix:** a Finance & Sales Cash / Bank Account ledger; `advance_funded` posts the company debit in the
  same transaction; backfill from confirmed funding advances (their rows are identifiable by type and by the advance's
  `funding_transaction_id`).
* **Regression tests:** company funding credits the custody once and debits the chosen company account once;
  reversal restores both; employee custody transfers touch no company account.
* **Review milestone:** before company cash / bank balances are reported from WorkPulse.

## BUG-050 — Goods Receipts list loads each receipt's lines to show its total

* **Source:** final engineering audit of the Purchase Request / Goods Receipt work, 2026-11-14. **Discovered:** 2026-11-14.
  **Status:** Open — the owner kept it out of that change set as a separate performance task.
* **Domain / files:** Inventory & Purchasing — `GoodsReceipt#total_value` (`items.sum(&:total_cost)`), rendered per
  row by `app/views/inventory/goods_receipts/index.html.erb`; `Inventory::GoodsReceiptsController#index` preloads
  `:supplier, :warehouse` only. Unchanged by that work (identical on `main` 36cb6f7).
* **Observed (query measurement):** one `SELECT goods_receipt_items … WHERE goods_receipt_id = ?` per listed receipt
  (4 receipts → 4 queries; the page grew from 20 to 28 queries when 8 receipts were added).
* **Expected:** a constant number of queries per page, whatever the number of receipts listed.
* **Impact:** response time grows with the page size; no correctness impact.
* **Recommended fix:** the receipt total from one grouped SQL sum for the listed page (or preload `:items` for it),
  keeping `GoodsReceipt#total_value` as the single definition of the total.
* **Regression tests:** a query-count spec — the list issues the same number of queries for 3 and for 30 receipts,
  and every row still shows its total.
* **Review milestone:** before the receipts list page size grows or its response time is reported as slow.

## BUG-051 — Devise self-service account routes (`/users/edit`, `PATCH`/`PUT /users`, `DELETE /users`) are live and bypass Organization & Access

* **Source:** Phase 1 audit of the self-service registration change (OA-S6 reversal), 2026-11-15. **Discovered:**
  2026-11-15. **Status:** **Resolved** (2026-12-08: PR #207 merged, merge
  `bde20c95`, not deployed; reconciled earlier the same day to In Progress; was Open — out of scope for the 2026-11-15 change
  by owner decision). **Reproduced on `main` `1a16acc2` (2026-12-08, request spec):** `DELETE /users` deleted a
  signed-in employee's own row and signed them out with no audit entry; `PATCH /users` with the current password
  changed the password (303) with no audit entry — the email in the same request was **not** applied; `GET
  /users/edit` 200; `GET /users/cancel` 302. Fix (recommended fix below) on branch
  `fix/bug-051-devise-self-service-routes`, PR #207 (commit `57d8e82c`, merge `bde20c95`): only `GET /users/sign_up` and `POST /users` are
  routed, the generator `edit.html.erb` is deleted, regression spec
  `spec/requests/security/devise_self_service_routes_spec.rb`.
* **Domain / files:** Organization & Access — `config/routes.rb` (`devise_for :users`, `registrations:
  "users/registrations"`, only `:passwords` skipped); `Users::RegistrationsController` inherits Devise's `edit`,
  `update`, `destroy` and `cancel`; `app/views/users/registrations/edit.html.erb` (the unstyled Devise generator view
  from the initial commit, with a "Cancel my account" `button_to … method: :delete`).
* **Observed (facts, `bin/rails routes -g registration`):** `GET /users/edit`, `PATCH /users`, `PUT /users`,
  `DELETE /users` and `GET /users/cancel` route to `users/registrations`. Devise requires a signed-in user for
  edit / update / destroy (`authenticate_scope!`) and the current password for `update`.
* **Suspected impact (code reading, not reproduced):**
  * `update` lets a signed-in user change their own **email** (a login identifier) and password with the current
    password. This bypasses `OrganizationAccess::Accounts` (D1 account-field interface) and writes no audit entry.
    Whether `email` passes the sanitizer as configured (`ApplicationController#configure_permitted_parameters` only
    adds `:login` for sign-in; Devise's default `account_update` keys include `email`) needs a probe.
  * `destroy` calls `resource.destroy` and signs the user out. It bypasses `OrganizationAccess::DeleteUser`, the
    owner / scope rules (`UserPolicy#destroy?`) and the audit trail. A user with history is protected by the
    `restrict_with_error` associations (the row survives, but Devise still signs out and reports success); a user
    without history (e.g. just registered) is deleted. The business owner is protected only by the
    `businesses.owner_id` foreign key (an unhandled error, not a rule).
  * `cancel` expires the Devise session data for an in-progress sign-up (low impact).
* **Expected:** account self-service either does not exist (routes skipped) or goes through Organization & Access
  services with their rules and audit entries.
* **Recommended fix:** `devise_for :users, …, skip: [ :passwords ]` plus `only: [ :new, :create ]` for registrations
  (e.g. `skip: [ :registrations ]` + explicit `devise_scope` routes for `new` / `create`), delete the generator
  `edit.html.erb`, and add request specs that the four routes are not routable. If self-service password change is
  wanted later, build it as an Organization & Access service with an audit entry.
* **Regression tests:** `GET /users/edit`, `PATCH /users`, `PUT /users`, `DELETE /users` → not routable (or 404) for a
  signed-in user; sign-up (`GET /users/sign_up`, `POST /users`) and sign-in keep working.
* **Review milestone:** none — Resolved 2026-12-08 (takes effect in Production on the next deploy).

## BUG-052 — A bulk shortage settlement into custody cannot be reversed

* **Source:** bulk settlement of Daily Reconciliation shortages into a custody account
  (branch `feat/bulk-settle-shortage-custody`), 2026-11-15. **Discovered:** 2026-11-15.
  **Status:** Open — known limitation; the owner decided not to implement a reversal in that change.
* **Domain / files:** Finance & Sales — `Finance::BulkShortageCustodySettler`, `CustodyTransaction`
  (`shortage_settlement_deposit`, `#shortage_settlement?`), `RemainingDepositBalanceTransaction#custody_transaction`,
  `Finance::TransactionVoider`.
* **Observed (design):** each settled shortage gets a positive `shortage_settlement_deposit` custody credit
  (source = the `RemainingDepositBalance`) and an append-only `settlement` ledger row naming that credit, and the
  balance closes as `settled`. The credit can never be voided on its own (model validation
  `shortage_settlement_void` + `TransactionVoider` refusal), because voiding it would take the cash back out of
  custody while the shortage stays settled. No other path undoes the settlement.
* **Expected:** an authorised user can correct an erroneous bulk settlement (wrong recipient, wrong days) with a
  dedicated reversal that, per shortage and in ONE transaction under the shortage lock order (DR → balance →
  custody account): posts the equal-and-opposite custody row linked to the original credit (never voids or edits it),
  appends a compensating ledger row on the balance, reopens the balance with its remaining amount restored, and
  audits both sides with a mandatory reason. The original credit and settlement row stay in the history.
* **Impact:** until then a mistake can only be corrected outside the application (e.g. a manual custody
  adjustment), which leaves the shortage marked settled and the two ledgers without a link — the audit trail
  explains it only through notes.
* **Recommended fix:** a `Finance::ShortageCustodySettlementReverser` (+ a reversal custody type mirroring
  `purchase_advance_funding_reversal`, a ledger transaction type for the reopening, policy method, DR timeline event,
  EN/AR keys); the partial unique index `idx_custody_txn_one_active_shortage_settlement` must then admit a new
  credit after a reversal (scope it to non-reversed credits).
* **Regression tests:** reversal restores the custody balance and reopens the balance with its full amount; both
  original rows stay unchanged; a second reversal is refused; a reversed shortage can be settled again; concurrent
  reversal and settlement serialise on the DR lock.
* **Review milestone:** before bulk custody settlement is used routinely, or at the first erroneous settlement.

## BUG-053 — Dispute reserve / release and shortage reassignment write a Remaining Deposit Balance without the shortage lock

* **Source:** concurrency review of the bulk shortage settlement, 2026-11-15. **Discovered:** 2026-11-15.
  **Status:** Open — outside the approved scope of that change (settlement, write-off, bulk settlement).
* **Domain / files:** Finance & Sales — `Finance::BankDisputes::RemainingBalanceReserver` (called from
  `BankDisputes::Creator`), `Finance::BankDisputes::RemainingBalanceReleaser` (from
  `BankDisputes::StatusTransitioner`), `Finance::RemainingDepositBalanceReassigner`.
* **Observed (code reading):** the shortage lock order is now DailyReconciliation row → balance row(s) by id
  (→ custody account), taken by `RemainingDepositBalanceSettler`, `RemainingDepositBalanceWriteOff`,
  `BulkShortageCustodySettler` and (DR row) `TillDepositRecorder`. The reserver / releaser read the balances
  without any lock and then `update!` `remaining_amount` / `status` from those reads; the reassigner checks `open?`
  without a lock.
* **Expected:** every writer of a Remaining Deposit Balance takes the same lock order and re-checks under it.
* **Impact (suspected, not reproduced):** a dispute reserved or released while the same balance is being settled /
  written off can wait on the balance row and then write a stale remaining amount or status (e.g. reopen a balance
  that was just settled); a reassignment can land on a balance closed a moment earlier.
* **Recommended fix:** lock the DR row, then the balances by id, and re-read them before computing shares / the
  release; re-check `open?` under the lock in the reassigner.
* **Regression tests:** two-connection specs in the style of
  `spec/services/finance/remaining_deposit_balance_concurrency_spec.rb` — dispute reserve vs settlement, release vs
  write-off, reassignment vs settlement.
* **Review milestone:** next Bank Dispute or Remaining Deposit Balance change.

## BUG-054 — Bulk-settle index specs fail from 16 Nov 2026 (fixed DR dates fall out of the 14-business-day index window)

* **Source:** new (CI on `main` and on the warehouse-access PRs #139–#149). **Discovered:** 2026-11-17. **Status:**
  **Resolved** by the PR that adds this entry.
* **Domain / files:** test suite — `spec/requests/finance/daily_reconciliations_bulk_settle_cash_spec.rb` (examples
  at lines 115, 128, 146, 154, 160, 174 before the fix) and
  `spec/requests/finance/daily_reconciliations_bulk_settle_custody_spec.rb` (138, 150, 159). Application code
  involved, unchanged: `DailyReconciliation::INDEX_RECENT_BUSINESS_DAYS` / `.within_recent_business_days`,
  `Finance::DailyReconciliationsController#restrict_to_index_history_window`, the bulk bar condition in
  `app/views/finance/daily_reconciliations/index.html.erb` (`can_bulk_settle && has_outstanding`).
* **Observed:** CI run 43827866157 on `main` `610bab48` (2026-11-16): 11,673 examples, 9 failures — every example that
  loads the index and expects the bulk-settle bar or its custody recipient list. `main` `a14a16a9` passed the day
  before (run 43747345558, 2026-11-15).
* **Cause:** the specs create their DRs on fixed business dates 2026-11-01 / 11-02 while running on the real clock.
  Users without full history access (`DailyReconciliationPolicy#view_full_reconciliation_history?`) see only the last
  14 business days on the index, and the bulk bar renders only when the listed DRs have outstanding shortages. From
  business day 2026-11-16 (midnight Asia/Riyadh, the test business's timezone) the window starts on 11-03, no DR is
  listed, the outstanding total is 0 and the bar is not rendered. Not a timezone, business-day calendar or
  application defect: the 14-day window is the intended behaviour (pinned by
  `daily_reconciliations_index_history_window_spec.rb`).
* **Not the cause:** the PostgreSQL errors in the CI job's "Stop containers" output are the database server log of
  expected negative-path examples; their counts by type are identical in the green run 43747345558.
* **Fix:** both specs pin the clock (`around` + `travel_to`, 2026-11-10 10:00 UTC = 13:00 in Riyadh, business day
  2026-11-10, window 2026-10-28 .. 11-10) and gain one example each asserting that business day and that both DRs are
  inside `DailyReconciliation.within_recent_business_days`. Every existing example and assertion is unchanged; no
  application, permission or factory change.
* **Regression tests:** the two specs. With an outer shifted clock (scratch harness that offsets the process clock,
  not `travel_to`), the old specs pass 29 / 0 at 2026-11-15 12:00 Cairo and fail 29 / 9 at 2026-11-16 12:00 Cairo;
  the fixed specs pass 31 / 0 at 2026-11-15 12:00, 11-16 00:30, 11-16 12:00, 12-01 12:00, 12-31 23:30,
  2027-01-01 00:30, 2027-02-15 12:00 and 2027-06-30 12:00 (Cairo).
* **Review milestone:** — (resolved).

## BUG-055 — Product form's nested per-warehouse settings write warehouses outside the user's warehouse scope

* **Source:** low-stock threshold audit (warehouse product availability plan). **Discovered:** 2026-11-17; the
  id-only delete path 2026-11-19. **Status:** **In Progress** — fixed on branch
  `security/product-warehouse-settings-scope` (Phase 0), not committed, reviewed or merged. **Escalated** — critical
  under the policy (unauthorized writes outside the user's warehouse scope).
* **Domain / files:** Inventory & Purchasing — `app/controllers/inventory/products_controller.rb` (`create`,
  `update`, `product_params`), `app/views/inventory/products/_form.html.erb`, `Product`
  (`accepts_nested_attributes_for :product_warehouse_settings, allow_destroy: true, reject_if: warehouse_id blank`).
* **Observed (before the fix):** `product_warehouse_settings_attributes` were assigned without any warehouse-scope
  check. A user with `manage_products` / `manage_inventory` assigned to Warehouse A could, by crafting the request:
  create a product carrying a setting for another warehouse; add a setting for another warehouse (indexed, array and
  mixed-with-allowed payloads); change or delete Warehouse B's setting; re-point A's setting to another warehouse;
  move B's setting into A by naming A with B's row id. Because Rails skips `reject_if` for rows marked `_destroy`,
  `{ id: <B's row>, _destroy: 1 }` with no `warehouse_id` deleted B's row (also in the single-row, non-indexed form).
  The edit form also rendered other warehouses' rows, disclosing their values. Another business's warehouse was
  already refused (model validation, 422) and another business's row id already raised `RecordNotFound` (404).
* **Expected vs actual:** writes touching a warehouse outside the user's scope or business are refused with nothing
  written; they succeeded (302 to the product page).
* **Fix:** `ProductsController#ensure_warehouse_settings_in_scope!` runs before any attribute is assigned (create
  and update). It reads the payload in every shape Rails accepts, collects each named warehouse and, for each row
  given by id, the warehouse that row belongs to now; refuses a row id that is not one of this product's settings, a
  warehouse not of the user's business, and (via `ensure_warehouses_accessible!`) any warehouse outside
  `accessible_warehouse_ids` — as `Pundit::NotAuthorizedError`. The form renders only in-scope rows
  (`@warehouse_setting_rows`).
* **Scope limit:** "the user's scope" is the live `User#inventory_warehouse_ids` rule: owners and non-owners without
  warehouse assignments may reach every warehouse of their business. The stricter `Inventory::WarehouseAccess`
  resolver is not yet activated (separate decision); the guard follows whichever rule is live.
* **Regression tests:** `spec/requests/security/product_warehouse_settings_scope_spec.rb` — 20 examples. On the
  unchanged controller and form (base `d697e93f`): 20 / 16 — 10 unauthorized writes succeeded, 1 disclosure on the
  edit form, and 5 cross-business cases were already refused but as 422 / 404 instead of not-authorized; with the
  fix 20 / 0. Add / re-point cases target a warehouse with no existing row so the unique index cannot be what
  refuses them. `product_references_spec.rb` characterization updated: a foreign warehouse is now refused as not
  authorized instead of 422.
* **Review milestone:** Phase 0 review.

## BUG-056 — Low-stock alerts ignore the product's "Low Stock Level"; three thresholds with three different rules

* **Source:** low-stock threshold audit. **Discovered:** 2026-11-17. **Status:** Resolved (pending merge).
* **Domain / files:** `Inventory::LowStockQuery#alerts`, `Product#low_stock?` / `#low_stock_level_for` /
  `scope :low_stock` (unused), `app/views/inventory/products/{index,_child_rows,show}.html.erb`,
  `app/views/inventory/products/_form.html.erb`.
* **Observed:** alerts, reports and purchasing read `products.reorder_level` (UI "Reorder Level", integer) for
  products without warehouse rows; product badges compare total stock with `products.low_stock_level` (UI "Low Stock
  Level" / "حد انخفاض المخزون"), which no alert reads; the show page falls back to `low_stock_level`. The two columns
  were equal only at their 2026-06-17 back-fill. Specs always set both equal, so none notices. `reorder_level` is an
  integer, so fractional thresholds (kg / l) are impossible. In local development data 34 products differ.
* **Impact:** a product can show a "Low stock" badge yet be missing from alerts and purchase suggestions, or the
  reverse.
* **Recommended fix:** the approved warehouse availability plan (per-warehouse thresholds only; one shared rule;
  reconciliation of the historical central-warehouse values before the switch).
* **Resolution (2026-11-21):** after the legacy values were transferred to the Central warehouse in Production,
  every product-level threshold was removed: `Product#low_stock?`, `#low_stock_level_for`, `#reorder_quantity_for`,
  `#low_stock_in?`, `scope :low_stock` / `:low_stock_notifiable`, the product-level badges, and the read-only
  legacy fields. Badges, alerts and suggestions use each warehouse's `ProductWarehouseSetting` only; `Product`
  ignores the four retired columns (`ignored_columns`). Regression: `warehouse_settings_single_source_spec.rb`,
  `product_tracking_and_retired_stock_fields_spec.rb`, `low_stock_query_spec.rb`.
* **Review milestone:** Warehouse availability Phases 4–5.

## BUG-057 — Configuring one warehouse's threshold silences every other warehouse of that product

* **Source:** low-stock threshold audit. **Discovered:** 2026-11-17. **Status:** Deferred.
* **Domain / files:** `Inventory::LowStockQuery#alerts`; `app/views/inventory/products/show.html.erb` (warehouse
  table); locale `inventory.products.no_warehouse_thresholds`.
* **Observed:** once a product has any `product_warehouse_settings` row, only the configured warehouses are
  evaluated; every other warehouse is never alerted, even at zero. The product page still shows those warehouses
  with a "(default)" threshold and a low badge, and the form hint says "the defaults above apply".
* **Recommended fix:** warehouse availability plan (explicit Active / Inactive / Not Configured; "Needs
  configuration" signal for stock without configuration).
* **Review milestone:** Warehouse availability Phases 2–5.

## BUG-058 — Total-stock low-stock fallback hides a warehouse's shortage; scoped users see it labelled "All warehouses"

* **Source:** low-stock threshold audit. **Discovered:** 2026-11-17. **Status:** Resolved (pending merge).
* **Domain / files:** `Inventory::LowStockQuery#alerts` (fallback branch),
  `app/views/inventory/shared/_low_stock_purchasing.html.erb`, `low_stock_selection_controller.js`.
* **Observed:** products without warehouse rows are checked once against the sum of all warehouses, so stock in one
  warehouse hides a shortage in another. For a warehouse-scoped user the sum covers only their warehouses but the
  alert is still shown as "All warehouses" (code reading; not reproduced).
* **Recommended fix:** kept during the transition by owner decision N2; removed in Phase 5 after reconciliation.
* **Resolution (2026-11-21):** the total-stock fallback (`products.reorder_level`) and the product-level
  `receive_low_stock_notification` gate were removed from `Inventory::LowStockQuery`; every alert now belongs to one
  warehouse, so the "All warehouses" label is gone too. A pair without an Active warehouse setting never alerts.
* **Review milestone:** Warehouse availability Phase 5.

## BUG-059 — Untracked products with ledger stock are left out of stock valuation reports

* **Source:** warehouse availability plan investigation. **Discovered:** 2026-11-19. **Status:** Deferred.
* **Domain / files:** `Inventory::Reports::CurrentStock`, `NoMovement`, `WarehouseSummary` (all filter
  `inventory_tracked`); no movement poster reads `track_inventory`.
* **Observed:** `track_inventory = false` never blocks a movement, but those products are excluded from current-stock
  value and warehouse value. Local development data: 8 untracked, non-parent products have movements.
* **Recommended fix:** owner decision N8 — include actual ledger stock in valuation regardless of the flag; keep
  `track_inventory` product-wide.
* **Review milestone:** Warehouse availability Phase 4.

## BUG-060 — Low-stock purchase picker suggests quantity 1 when no reorder quantity is set

* **Source:** low-stock threshold audit. **Discovered:** 2026-11-17. **Status:** Deferred.
* **Domain / files:** `app/views/inventory/purchase_requests/_low_stock_picker.html.erb`.
* **Observed:** a zero reorder quantity pre-fills `1`, a quantity nobody configured.
* **Recommended fix:** owner decision D5 / plan §11 — leave blank and require input.
* **Review milestone:** Warehouse availability Phase 4.

## BUG-061 — Product create / update — including threshold and warehouse-setting changes — writes no audit entry

* **Source:** low-stock threshold audit. **Discovered:** 2026-11-17. **Status:** Deferred.
* **Domain / files:** `Inventory::ProductsController#create` / `#update` (`@product.save` / `@product.update`, no
  service, no `log_audit`).
* **Recommended fix:** audited availability service (`log_audit!`) per the plan; product-level edits per a later
  decision.
* **Review milestone:** Warehouse availability Phase 1.
* **Update 2026-11-19 (Phase 2, PR #153, not merged):** the warehouse-setting part is resolved. The product form no longer
  carries per-warehouse rows (`accepts_nested_attributes_for :product_warehouse_settings` removed; a request that still
  sends `product_warehouse_settings_attributes` is refused before anything is assigned); every availability change goes
  through `Inventory::ProductAvailabilityManager` (`log_audit!`) from the warehouse Products tab and the product page's
  Warehouse Availability card. Product-level create / update (name, prices, legacy product-wide thresholds) still writes
  no audit entry — still Deferred.

## BUG-062 — Product import writes thresholds only to the product-level "Low Stock Level", which no alert reads

* **Source:** low-stock threshold audit. **Discovered:** 2026-11-17. **Status:** Deferred.
* **Domain / files:** `Inventory::Imports::ProductImporter` ("Low Stock Level", "Reorder Quantity" columns).
* **Recommended fix:** owner decision N9 — apply to the selected target warehouse's settings; reject without one.
* **Review milestone:** Warehouse availability Phase 4.

## BUG-063 — Destroying a product removes every warehouse's settings, including warehouses outside a scoped user's reach

* **Source:** Phase 0 review. **Discovered:** 2026-11-19. **Status:** **In Progress** — fixed on PR #153's branch (Phase 1, unit 5), not committed, reviewed or merged.
* **Domain / files:** `Product has_many :product_warehouse_settings, dependent: :destroy`;
  `Inventory::ProductsController#destroy` (allowed only when `has_inventory_history?` is false).
* **Observed (code):** a user allowed to destroy products, assigned to one warehouse, deletes the product's settings
  for every warehouse. Only products with no inventory history are affected; no movement or document is lost.
* **Deferral reason:** product deletion is a catalogue-level action outside Phase 0; changing who may delete products
  needs an owner decision.
* **Recommended fix:** with availability rows (Phase 1) never delete configuration; refuse destroying a product that
  has availability rows outside the actor's scope, or archive instead.
* **Review milestone:** owner decision; Warehouse availability Phase 1.
* **Fix (Phase 1, unit 5):** deletion goes through `Inventory::ProductDeletion` (ids, business scope,
  `ProductPolicy#destroy?`, row lock): refused unless the product is archived, has no inventory history and is
  referenced by nothing — no availability row in ANY warehouse (Active or Inactive), purchase request line, laundry
  consumption, stock issue import row or legacy variant (BUG-064). A permitted deletion writes a fail-closed audit entry
  (`log_audit!`) with a product snapshot. `Product has_many :product_warehouse_settings` is now
  `dependent: :restrict_with_error` (backstop for any other destroy path).
* **Regression tests:** `spec/services/inventory/product_deletion_spec.rb` (9), `spec/requests/inventory/product_deletion_spec.rb`
  (3 — all 3 fail on the previous controller and model, pass with the fix).
* **Still open (Phase 2):** the product form's nested `product_warehouse_settings_attributes` keep `allow_destroy`, so the
  form can still delete one warehouse's row (unaudited, BUG-061); the Products tab and availability card replace that form.

## BUG-064 — Deleting a product referenced only by a purchase request line fails with a foreign-key error

* **Source:** fail-open / BUG-063 investigation. **Discovered:** 2026-11-19. **Status:** **In Progress** (with BUG-063).
* **Observed:** `Product#has_inventory_history?` does not cover `purchase_request_items`, `laundry_batch_consumptions`,
  `stock_issue_import_rows` or `product_variants`; `@product.destroy` then raised `ActiveRecord::InvalidForeignKey` (500).
  The transaction rolled back, so nothing was lost.
* **Fix:** `Inventory::ProductDeletion` checks those references first and refuses with a message.

## BUG-065 — Laundry batch consumption ignores the user's warehouse scope

* **Source:** fail-open investigation. **Discovered:** 2026-11-19. **Status:** **In Progress** — fixed in `6f910a83`
  (PR #153), not merged.
* **Observed:** `Laundry::LaundryBatchConsumptionsController#create` loaded `business.warehouses.find(params[:warehouse_id])`
  and posted an OUT movement from any warehouse. `record_batch_consumption` left the permission registry, but
  `PermissionRole#has_permission?` is an array check, so a role saved before still passes `can?`.
* **Fix:** warehouse from `policy_scope(Warehouse)` in the controller; `LaundryBatchService#record_consumption` re-checks
  business and scope before any movement. Tests: `spec/requests/laundry/batch_consumption_warehouse_scope_spec.rb`
  (6 of 11 fail on the previous code).

## BUG-066 — Successful product deletion shows a missing-translation flash

* **Source:** Phase 1 unit 5. **Discovered:** 2026-11-19. **Status:** **In Progress**.
* **Observed:** `ProductsController#destroy` used `t("inventory.products.destroyed")`, defined in neither locale.
* **Fix:** EN and AR keys added with the deletion refusal messages; asserted by `spec/requests/inventory/product_deletion_spec.rb`.

## BUG-067 — Product import crashes when its opening-balance adjustment is refused

* **Source:** Phase 1 unit 6 importer trace. **Discovered:** 2026-11-19. **Status:** **In Progress** (PR #153, not merged).
* **Observed:** `Inventory::Imports::ProductImporter#post_opening_balances` raised `ActiveRecord::Rollback` when
  `AdjustmentPoster` refused the opening balance, so the transaction block returned `nil`, `#call` returned `nil` and
  `ProductsController#run_import` raised `NoMethodError` (`ok?` for nil) — a 500, with the reason lost. Reachable today
  with any row that has Current Stock but no Initial Cost (`opening_balance_needs_cost`), whenever a warehouse is chosen.
  Nothing was imported (the rollback worked).
* **Fix:** the importer still rolls the whole import back, and returns `Result#opening_errors` (the adjustment's
  messages, which name the product and reason); the controller redirects to the import page with
  `inventory.imports.opening_balance_refused` naming the warehouse. An Inactive product/warehouse pair cannot reach
  this path (the importer only creates new products, which have no availability row), but would surface the same way.
* **Regression tests:** `spec/services/inventory/imports/product_importer_opening_balance_spec.rb`,
  `spec/requests/inventory/product_import_opening_balance_spec.rb` (3 of 5 fail on the previous importer).

## BUG-068 — A parent product's page crashes when the parent has child products

* **Source:** Phase 2 product page work. **Discovered:** 2026-11-19. **Status:** Resolved — obsolete (2026-11-21).
  The Product Family feature was removed entirely (no parent page, no children list, no child stock totals);
  pending merge of `chore/remove-product-level-stock-settings`.
* **Observed:** `Inventory::ProductsController#show` (parent branch) and `#children` computed child stock totals with
  `.group(:product_id).sum(Arel.sql(Inventory::StockLevels::SIGNED_SUM))`. `SIGNED_SUM` already contains `SUM(...)`,
  so PostgreSQL refuses `SUM(COALESCE(SUM(...), 0))` (`PG::GroupingError: aggregate function calls cannot be
  nested`) — a 500 for every parent product that has children. Reproduced against the test database with the same
  query as on `main`.
* **Fix:** both call sites sum `Inventory::StockLevels::SIGNED` (the per-movement signed quantity), as every other
  grouped stock sum does.
* **Regression test:** `spec/requests/inventory/product_warehouse_availability_card_spec.rb` (parent product page and
  children list render with the children's stock).

## BUG-069 — `common.yes` / `common.no` translations are missing (unquoted YAML keys)

* **Source:** Phase 2 Arabic review of the product page. **Discovered:** 2026-11-19. **Status:** **In Progress**
  (PR #153, not merged).
* **Observed:** `config/locales/en.yml` and `ar.yml` define `common: yes: … no: …` unquoted. YAML 1.1 (Psych) loads
  `yes` / `no` as the booleans `true` / `false`, so `t("common.yes")` / `t("common.no")` are missing in both locales
  and render Rails' humanized fallback — "Yes" / "No" in English even in the Arabic UI (e.g. the product page's
  Track Inventory and alert badges). Another `"yes"` key elsewhere in each file was already quoted.
* **Fix:** quote the two keys in both files (`"yes":`, `"no":`).
* **Regression test:** `spec/requests/inventory/product_warehouse_availability_card_spec.rb` ("renders in Arabic":
  no missing translation on the product page).

## BUG-075 — Payroll recommendations ignore the viewer's scope for non-payroll signals

* **Source:** Home dashboard consolidation (PR #166) restoration review. **Discovered:** 2026-12-02.
  **Status:** **Open** — deferred by owner decision D4 (2026-12-02); not fixed in PR #166.
* **Observed:** `Payroll::RecommendationEngine` receives the viewer's payroll scope (`payroll_entries`,
  `payroll_branch_ids`) and honours it for the payroll-cost signals, but `high_branch_lateness`,
  `employees_needing_schedule_adjustment` and `missing_checkout_pattern` read the whole business
  (`@business.users`, every active branch), and `pending_payroll_review_warning` counts every period. A viewer whose
  `view_payroll` is branch-scoped therefore sees named employees and branches outside that scope.
  `employees_needing_schedule_adjustment` also runs `Employee::PerformanceScorer` once per active employee (one query
  each).
* **Exposure:** the payroll dashboard (`PayrollDashboardPolicy#index?`: `view_payroll` + `view_payroll_analytics`) and,
  since PR #166, Home's payroll recommendations, which use exactly the same gate and inputs and are cached 10 minutes
  per viewer (`Dashboard::Insights`). The former Operations page showed them to `view_reports` holders; that exposure
  was removed with the page.
* **Fix direction:** pass the viewer's attendance/employee scope into the engine and restrict every non-payroll
  signal to it; batch the per-employee scoring over preloaded records (as `Dashboard::Insights` does).

## BUG-076 — Branch Comparison's warehouse reconciliation drops quantities returned from transit

* **Source:** inventory architecture review (warehouse linking removal), 2026-12-02. **Discovered:** 2026-12-02.
  **Status:** **Resolved** (fix branch `fix/branch-comparison-transfer-return`).
* **Observed:** `Inventory::Reports::BranchComparison#period_flows` bucketed `transfer_in` / `transfer_out` but not
  `transfer_return` — the IN movement that puts a dispatched quantity back into its SOURCE warehouse when a
  via-transit transfer's shortfall is resolved "return to source". The source warehouse's period closing therefore
  missed the returned quantity and no longer reconciled with Current Stock (`WarehouseRow#reconciles?` false): a
  source with 100, a 30-unit dispatch, 26 received and 3 returned showed closing 70 against 73 on hand.
* **Fix:** `transfer_return` is counted in the source warehouse's `transfers_in` bucket. `transit_in` / `transit_out` /
  `transfer_loss` only ever touch the system transit warehouse, which is never an operational row.
* **Regression test:** `spec/services/inventory/reports/branch_comparison_transfer_return_spec.rb`.

## BUG-077 — Inventory dashboard movement summary does not add up for via-transit transfers

* **Source:** found while fixing BUG-076. **Discovered:** 2026-12-02. **Status:** **Resolved** 2026-12-03 (fix branch
  `fix/bug-077-dashboard-transit-reconciliation`).
* **Observed:** `Inventory::Reports::MovementSummary.bucket_for` maps no via-transit reason (`transit_in`,
  `transit_out`, `transfer_loss`, `transfer_return`). Its class comment promises the buckets add up to the ledger's
  net movement; with via-transit transfers they do not. For an unscoped viewer (owner: every warehouse, the transit
  warehouse included) a 30-unit dispatch / 26 received / 3 returned / 1 written off gives transfers_out 30 and
  transfers_in 26 (net −4) while the ledger's net is −1 (the loss). A warehouse-scoped viewer sees the returned 3 at
  the source missing from its flows.
* **Exposure:** the Inventory dashboard's movement summary and net-movement figures (`Inventory::DashboardController`).
  Stock levels, valuation and every other report are unaffected (they read the ledger directly).
* **Reproduced:** on `main` (74b278f2) a plain 30-unit dispatch showed an owner net movement of −30 against a ledger
  net of 0 — the dispatched stock vanished from the business-wide flow while it was in transit.
* **Fix:** `transfer_return` counts as a transfer in (as in BUG-076). The transit legs form a new signed `in_transit`
  bucket — the change in goods on the way: `transit_in` − `transit_out` − `transfer_loss` (dispatched − received −
  returned − written off) — so `net = receipts − issues + transfers_in − transfers_out + adjustments + in_transit`
  equals the ledger's signed sum for the same business, period and warehouse scope. A business-wide net therefore
  changes only by what really left the business (a write-off); `transit_losses` shows the written-off part on its own
  (already inside `in_transit`, never added twice). Warehouse balances, Current Stock and the dashboard's In Transit
  row were already correct and are unchanged.
* **Authorization:** transit is business-wide, so the In transit flow is shown only to a viewer of every warehouse
  (owner) — the rule `WarehouseSummary#transit_row` already applies. A scoped viewer's warehouse ids never include the
  transit warehouse (`Inventory::WarehouseAccess` uses `.operational`; the database refuses it in role scopes), so their
  summary is their own warehouses' ledger only — the dispatch out of their source, the receipt into their destination,
  a return into their source — even when both ends of a transfer are in scope.
* **Regression tests:** `spec/services/inventory/reports/movement_summary_transit_spec.rb` (12 examples, all failing on
  the previous code), `spec/requests/inventory/dashboard_transit_reconciliation_spec.rb`. Its scoped-viewer example
  previously passed without rendering the dashboard (the user lacked `view_inventory_reports`); it now asserts a 200.

## BUG-078 — Role Edit scope-picker browser specs fail intermittently in CI

* **Source:** CI of the inventory architecture PRs. **Discovered:** 2026-12-02. **Status:** **Resolved** 2026-12-03 — a
  real race in the picker, not a test-timing issue (fix branch `fix/browser-race-conditions`).
* **Observed:** headless-Chrome system specs of the Role Edit scope picker intermittently fail to find the picker
  (`Capybara::ElementNotFound` for `[data-testid='scope-picker']`, or no `[data-testid='scope-picker'][open]`), with
  no related code change: `spec/system/inventory/permission_role_scope_picker_spec.rb:133` failed on `main` itself
  (runs 46621913867, 46856850665) and on PR #168 (run 46888959935, twice), `permission_role_optional_scope_reset_spec.rb:33`
  on PR #168, and `permission_role_inventory_sections_spec.rb:30` on `feature/unified-home-dashboard` (run
  46808323314). The same examples pass locally and on re-runs.
* **Root cause (confirmed):** `inventory_scope_picker_controller.js` closes the dialog on Apply / Cancel / Escape;
  the browser delivers the dialog's `close` event as a separate task. When another chip opened the picker before that
  task ran (every failing example reopens it right after closing it), `open()` set the new target and called
  `showModal()`, and the stale `close` event then reached `closed()`, which saw an active row and closed the NEW
  picker. A fast user could hit the same: the picker would vanish right after opening. Also explains
  `permission_role_live_summary_spec.rb:74` (PR #168 run 46888959935) and `permission_role_inventory_sections_spec.rb:30`.
* **Fix:** `closed()` ignores a close event once the dialog is open again. Pinned deterministically by two browser
  examples that close (Cancel / Apply) and reopen on another chip in ONE script, so the stale event always arrives
  after the reopen: both fail on the old code every run, pass with the fix.

## BUG-079 — A product thumbnail that fails to load before the page's module script runs stays a broken image

* **Source:** CI of PR #175 (`product_thumbnails_spec.rb:63`, run 46927431037). **Discovered:** 2026-12-03.
  **Status:** **Resolved** 2026-12-03 (fix branch `fix/browser-race-conditions`).
* **Root cause:** the capture-phase `error` listener that swaps a failed `.pthumb__img` for the placeholder was
  registered in `application.js`, an ES module (deferred). An image whose request failed before the module ran fired
  its `error` event with no listener, so it stayed broken; whether it did depended on network timing.
* **Fix:** the listener moved to a classic inline script in the layout's `<head>`, before `<body>` is parsed and
  before any module, so no thumbnail can fail before it exists; the document outlives Turbo visits. A browser
  example pins that order.

## BUG-080 — `ApplicationHelper#local_time` nil example fails when run on its own

* **Source:** focused spec run while working on the app-icon rebrand (`spec/helpers/application_helper_spec.rb:16`).
  **Discovered:** 2026-12-05. **Status:** Open. **Severity:** Low (test only; no production impact).
* **Symptom:** `#<ActionView::Base …> does not implement: current_user` from
  `allow(helper).to receive(:current_user)`. Reproduces on a clean checkout of `main` (8fc37d25), both for the single
  example and for the whole file (22 examples, 1 failure); the other 21 examples pass.
* **Suspected cause (not yet confirmed):** with partial-double verification on, the stub needs `current_user` to
  exist on the helper's view. The sibling examples `create(:user)` before stubbing, which loads the User model and
  Devise mapping that define it; the nil example stubs first, so its result depends on load order.
* **Not done:** the spec was left unchanged (no unrelated test edits in the rebrand). A fix would make the example
  independent of load order, e.g. stub only after loading the Devise mapping, or test the nil branch without stubbing
  `current_user` (`local_time(nil)` returns before reading it).

## BUG-081 — English Expenses table scrolls sideways when the list is 860–939px wide

* **Source:** global layout PR 1 (`feature/global-layout-nav`), `expenses_index_responsive_spec.rb` at 1024px (EN).
  **Discovered:** 2026-12-05. **Status:** **Resolved** 2026-12-05 (same branch). **Severity:** Low (layout only).
* **Symptom:** in English, a list 860–939px wide is in table mode, but the 8 visible English columns (longer dates,
  status and button labels) need ~923px, so `.expense-list__table` scrolled sideways (19px at a 904px list).
  Arabic fits its table from 860px.
* **Pre-existing:** on the old layout the band was reached at screens of roughly 1324–1360px. The slimmer navigation
  of PR 1 (icon rail + tab strip below 1280px) gives a 1024px screen a 904px list, which moved a common width into it.
* **Fix:** English lists below 940px (the width BUG-012 already proves fits) use the card layout: the card block is
  repeated for 860–939px with every selector scoped to LTR (container queries cannot test the page direction; the
  copy carries a keep-in-sync note), and the note is not also folded under the amount there. Arabic is unchanged.
* **Tests:** `expenses_index_responsive_spec.rb` (EN cards / AR table at 1024px, EN table at 1300px),
  `expenses_index_notes_spec.rb` (EN 1024px: the note shows once, in the card).

## BUG-082 — Recurring expenses are judged due on the server's UTC calendar date, not each business's business day

* **Source:** SaaS readiness audit (2026-12-08). **Discovered:** 2026-12-08. **Status:** **Resolved** — fix
  `4b253db2` on `fix/bug-082-recurring-expense-business-day` (PR #209, merge `62835ac4`, 2026-12-08; not deployed).
* **Domain / files:** Finance & Sales — `app/jobs/finance/generate_due_recurring_expenses_job.rb`
  (`perform(on: Date.current)`), `app/services/finance/recurring_expense_generator.rb` (`next_run_on <= Date.current`).
* **Observed (code + fixed-clock specs on `main` `1a16acc2`):** the daily job (06:30, `config/recurring.yml`) used one
  date for every business — `Date.current`, the process zone (UTC; `config.time_zone` is not set) — and the generator
  checked "due" against the same date. CLAUDE.md requires `BusinessDay.current(context: business)` (timezone +
  `business_day_start_hour`). At 06:30 UTC a New York business (rollover 06:00) is still on the previous business
  day, yet its template due "today" was generated; a Riyadh business with rollover 00:00 at 22:00 UTC is already on
  the next business day, yet its template due that day was refused as `not_due` until the next run; a Riyadh
  business with rollover 10:00 was generated at 09:30 local, before its business day began.
* **Impact:** a pending expense dated (and scheduled) one business day early, or generated a day late; no duplicate —
  the template row lock and the partial unique index `expenses(source_recurring_expense_id, expense_date)` already
  make retries idempotent. Only relevant when a business's business day differs from the UTC date at run time.
* **Fix:** the job processes each business that has an active template on its own `BusinessDay.current` (an explicit
  `on:` still overrides it for every business); the generator's not-due check uses the template business's business
  day. Per-template error isolation, catch-up cap, row lock and unique-index backstop unchanged; `force:` ("Generate
  now") unchanged. No schema change.
* **Regression tests:** `spec/jobs/finance/generate_due_recurring_expenses_job_spec.rb` (per-business business day:
  New York vs Riyadh at one instant, UTC-behind case, `business_day_start_hour`, idempotent re-run) and
  `spec/services/finance/recurring_expense_generator_spec.rb` (due / not due by business day). 5 of the 6 new
  examples fail on the unchanged code; all pass with the fix.
* **Review milestone:** none — Resolved 2026-12-08 (takes effect in Production on the next deploy).

## BUG-083 — API attendance summary report admits `view_employees` / `manage_employees` holders without `view_attendance`

* **Source:** permissions audit 2026-11-28, finding F2 (`docs/security/permissions_audit_2026-11-28.md`); registered
  2026-12-10 during the API Foundation work. **Discovered:** 2026-11-28. **Status:** **In Progress** — the original
  fix (`a3537c98`, PR #222) was merged on 2026-12-10 into its stack base `feature/api-authorization-net` 11 seconds
  after that branch had itself been merged into `main` (#221), so the fix never reached `main` (audit 2026-12-11,
  finding H2). **Resolved:** re-landed unchanged (`git cherry-pick -x a3537c98`) by PR #233, merged 2026-12-11
  (`f363545c`). Not deployed.
* **Domain / files:** Attendance & Payroll — `app/controllers/api/v1/reports/attendance_controller.rb`,
  `Api::V1::BaseController#require_manager!`, `app/services/reports/attendance_summary.rb`.
* **Observed (code):** `GET /api/v1/reports/attendance` was gated by `require_manager!`
  (`manage_employees || view_employees`) and returned per-employee present / late / absent / early-leave / overtime
  days and minutes. A user holding `view_employees` without `view_attendance` received attendance data for the
  branches of their scope. Denials answered 401 instead of 403 (baseline D3).
* **Expected:** attendance data requires `view_attendance`; branch coverage is that permission's own branch scope.
* **Impact:** unauthorized read of attendance data within the caller's branch scope; no cross-business exposure
  (business from `current_user`, branch resolved inside it).
* **Fix:** `AttendanceRecordPolicy#summary_report?` (`can?(:view_attendance)`), called with
  `authorize AttendanceRecord, :summary_report?` before any branch or date handling; branch scope resolved from
  `view_attendance` only (it already decided first for every caller who now passes the gate);
  `require_manager!` (no other caller) removed; the endpoint's exemption from the API authorization safety net
  (PR #221) removed. Denials are now `403 Forbidden` (legacy envelope). No schema change.
* **Regression tests:** `spec/requests/api/v1/reports/attendance_authorization_spec.rb` (403 for no role,
  `view_employees` only, `manage_employees` only, and before branch resolution; 200 with `view_attendance` limited to
  its own scope, never borrowing a wider `view_employees` scope; owner; invalid date 422; Devise 401),
  `spec/policies/attendance_record_policy_spec.rb` (`summary_report?`), updated examples in
  `spec/requests/api/v1/security/cross_business_authorization_spec.rb` and
  `spec/requests/api/v1/characterization/payroll_spec.rb`.
* **Review milestone:** mark Resolved after the fix PR merges.

## BUG-084 — Payroll entry totals mix Float arithmetic into money; the minutes overtime override can round one cent off

* **Source:** final review of PR #240 (2026-12-13). **Discovered:** 2026-12-13. **Status:** **Open** — deferred;
  recorded only, no code changed. Changing it changes how payroll figures are computed, so it needs owner approval.
* **Domain / files:** Attendance & Payroll — `app/models/payroll_entry.rb`: `#recalculate_totals!`
  (`net = base_salary.to_f + overtime + …`), `#resolve_overtime_pay` and `#prorated_overtime_pay`
  (`calculated_pay.to_f * minutes / calculated_overtime_minutes`, then `Float#round(2)`).
* **Observed (Ruby reproduction, 2026-12-13):** line-item sums are `BigDecimal`, but base salary and overtime enter
  the net figure as `Float`. With a "minutes" overtime override, the prorated pay is computed and rounded in
  `Float`: calculated overtime pay 1,943.07 with 694 of 956 minutes approved is exactly 1,410.555; `Float` gives
  1,410.55, decimal half-up gives 1,410.56. In 100,000 random cases (pay up to 5,000.00, up to 6,000 minutes) 19
  differed by 0.01. The net-salary sum itself showed no difference in 200,000 random cases within the column range
  (`decimal(12, 2)`); its exposure is theoretical.
* **Impact:** a minutes-overridden overtime figure (and so net salary) can be 0.01 lower than the decimal result.
  Stored figures of finalized and paid periods are frozen (PR #240) and must not be recomputed if this is fixed.
* **Expected:** money computed in `BigDecimal` end to end, rounded once to 2 dp half away from zero (as
  `Finance::MoneySplitter`).
* **Recommended fix:** replace the `to_f` conversions in `#recalculate_totals!`, `#resolve_overtime_pay` and
  `#prorated_overtime_pay` with `BigDecimal` arithmetic (`to_d`), keeping the current order of operations. Applies
  to open periods only on their next recalculation; no migration, no backfill.
* **Recommended tests:** a model spec for `#prorated_overtime_pay` on the tie above (expects 1,410.56); a spec that
  `#recalculate_totals!` returns `BigDecimal` totals equal to the exact decimal sum for large values near the column
  limit; a characterization spec, run before the change, recording that no figure moves except on half-cent ties;
  a spec that a finalized period's stored figures are unchanged after the change.
* **Review milestone:** owner decision on whether to apply the fix (and from which period).

## BUG-085 — First concurrent use of a messaging channel can answer 500 (`ChannelState.for!` rescue inside an aborted transaction)

* **Source:** authentication modernization, `spec/services/organization_access/identity/email_sign_in_concurrency_spec.rb`
  (2026-12-19). **Discovered:** 2026-12-19. **Status:** **Resolved** 2026-12-19 (owner-approved fix, uncommitted on
  branch `feature/auth-modernization`).
* **Domain / files:** Messaging — `app/models/messaging/channel_state.rb` (`ChannelState.for!`), called by
  `app/services/messaging/circuit_breaker.rb` (`allow?` → `locked_state`) inside `ChannelState.transaction`.
* **Observed (2026-12-19):** with no `messaging_channel_states` row for a channel yet (a fresh database), three
  simultaneous `EmailSignIn#start` calls on separate connections: one `create!` wins; a loser's `create!` raises
  `ActiveRecord::RecordNotUnique`, which aborts the surrounding transaction, so the rescue's `find_by!` raises
  `ActiveRecord::StatementInvalid` (`PG::InFailedSqlTransaction`). Passes when run alone (no race).
* **Expected:** every concurrent caller gets the one row.
* **Impact:** the losing request fails (500) once, only while a channel's row does not exist yet — the first uses
  of that channel in a database. Afterwards the row exists and the path is never taken. Any OTP flow can hit it.
* **Recommended fix:** create the row in a savepoint — `transaction(requires_new: true) { create!(channel: channel) }`
  — so the rescue's `find_by!` runs in a healthy transaction (or `insert_all … on_duplicate: :skip` + `find_by!`).
* **Recommended tests:** a two-connection spec that races `Messaging::CircuitBreaker.allow?` on a channel with no
  row and expects every caller to get `true`.
* **Review milestone:** next Messaging change.
* **Root cause (confirmed):** `for!` ran `create!` without a savepoint inside `CircuitBreaker`'s transaction; a
  second latent path was the model's uniqueness validation raising `RecordInvalid` when the winner committed between
  the loser's `find_by` and its validation query.
* **Fix:** `ChannelState.for!` now inserts with `INSERT … ON CONFLICT (channel) DO NOTHING` (`insert_all …
  unique_by: :channel`) and then reads the row, so a concurrent insert never raises and never aborts the caller's
  transaction. Column defaults and the channel CHECK constraint keep the row valid.
* **Verification:** `spec/services/messaging/channel_state_concurrency_spec.rb` (four simultaneous first
  `CircuitBreaker.allow?` calls and three simultaneous `for!` calls inside transactions, on separate connections,
  starting from an empty table) failed 3/3 before the fix with `PG::InFailedSqlTransaction` and passes 3/3 after it.
  The workaround in `email_sign_in_concurrency_spec.rb` was removed; full relevant regression 3,955 examples, 0 failures.

## BUG-086 — OTP delivery fell back to a merely enabled (not live) SMS channel after a WhatsApp rejection

* **Source:** local Meta WhatsApp test (development opt-in, `docs/architecture/whatsapp_otp_pause_and_resume.md` §7,
  §10 item 1). **Discovered:** 2026-12-24. **Status:** **Resolved** 2026-12-24 (owner decision D1, WhatsApp OTP
  consolidation into `main`).
* **Domain / files:** Identity / Messaging — `app/jobs/verification/deliver_code_job.rb` (`#send_code`,
  `#after_failure`).
* **Observed:** a WhatsApp send through Meta's test number failed at once (`132001`, template missing); the job then
  sent the same code by SMS. In development the SMS channel is enabled but not live (Fake adapter), so the "SMS" reached
  no one, yet the challenge showed as submitted and the user saw the code screen.
* **Expected vs actual:** a fallback may use only an **available** channel (live and its breaker closed), as
  `Verification::DeliveryStatus` (the provider-callback path) and `Verification#allowed_channel` already required;
  the job's two fallbacks (immediate rejection; WhatsApp's transient retries exhausted) checked only the country list
  (`Messaging.deliverable?`).
* **Impact:** Production none today (SMS `enabled: false`, so the fallback attempt was skipped and failed safely).
  Development and any deployment with an enabled-but-not-live SMS channel: a code screen with no message, and a
  fallback attempt recorded against a channel that must not carry OTP traffic (audit L12).
* **Fix:** both fallbacks go through `#fallback_possible?` = `Messaging.available?(sms)` **and**
  `Messaging.deliverable?(sms, destination)`. With SMS unavailable the challenge ends `delivery_state: "failed"` with
  no valid code; the user may resend (cooldowns and limits apply).
* **Verification:** `spec/services/verification_channel_fallback_spec.rb` "SMS fallback only to an available channel
  (BUG-086)": SMS enabled but not live (immediate rejection, and transient retries exhausted) and SMS breaker open.
  The three examples failed 3/3 against the previous job and pass after the fix; the fallback, job and cap-race specs
  pass (37 examples, 0 failures).

## BUG-087 — Signed-out request to `/admin/users` answers 500 instead of redirecting to sign-in

* **Source:** dev end-to-end verification of the National ID photo export. **Discovered:** 2026-12-24.
  **Status:** Open. **Priority:** Low. **Evidence:** Confirmed (development server).
* **Domain / files:** Organization & Access / Workforce — `app/controllers/admin/users_controller.rb`
  (`include ActiveStorage::Streaming`, which includes `ActionController::Live`).
* **Observed:** `curl http://localhost:3000/admin/users` without a session → `500`, log
  `UncaughtThrowError (uncaught throw :warden)`. `/admin/branches` (no Live) → `302` to `/users/sign_in`.
* **Expected vs actual:** every admin page redirects a signed-out visitor to sign-in; this controller's actions run in
  Live's own thread, so Devise's `throw :warden` from `authenticate_user!` cannot reach Warden's `catch` in the
  middleware.
* **Impact:** fails closed — nothing is shown or exported — but a signed-out user (expired session) sees an error page
  instead of the sign-in screen on Employees, Employee pages and the exports. Predates the photo export; the request
  specs do not reproduce it (Live does not use a separate thread in the test environment).
* **Deferral reason:** not part of the photo-export change; changing how the Employees controller streams affects
  every action of it.
* **Recommended fix:** keep Live only where streaming is needed — move `national_id` and `export_id_documents` to a
  small dedicated controller that includes `ActiveStorage::Streaming`, or authenticate before Live spawns its thread.
* **Regression test:** a development/production-like request (Live threading on) to `/admin/users` signed out →
  redirect to sign-in.

# ADR: Self-approval per approval type

**Status:** Accepted (owner decision D-7, 2026-12-13; payroll adjustment rule D-2, 2026-12-13; stock transfer rule DEC-1, 2026-12-15).
**Date:** 2026-12-14
**Related:** `Approvals::SelfApproval`, `Payroll::AdjustmentApproval`, `Business#stock_issue_self_approval`,
PR #247 (owner-created payroll adjustments stay pending).

## Context

Work Pulse has many human approval workflows: employee requests, payroll adjustments, expenses, balance requests,
employee data requests, purchase requests, stock issues, stock counts and stock transfers. Each one answers the same
question: may the person who created or submitted an item also approve it? The answers grew one workflow at a time,
with different owner exceptions, so the product rule had to be written down once.

## Decision

1. **Self-approval is decided per approval type.** There is **no global self-approval switch**. Each workflow has
   its own rule, and, where the product allows it, its own business-level setting. Today only the Standard Stock Issue
   has such a setting.
2. **A rule never widens authority.** Self-approval, where allowed, only lifts the "different person" requirement. The
   approver still needs the workflow's own approval permission and its scope.
3. **Every self-approval that is allowed is recorded as such** in that workflow's audit trail.
4. **Rules per approval type**:

| Approval type | Creator / submitter may approve? | Where enforced |
|---|---|---|
| Employee requests (salary advance, late permission, early leave, punch correction) | **Never.** Neither the employee the request is for nor the person who submitted it on their behalf. | `Requests::Approver`, `Approvals::SelfApproval` |
| Payroll adjustments (standalone, bulk, payroll review, API) | **Never, owner included.** Created *Pending*; a different user with `approve_adjustments` approves (D-2). | `Payroll::AdjustmentApproval`, `PayrollAdjustment#creator_is_not_approver` |
| Employee data requests | **Never.** The submitter cannot review their own submission. | `EmployeeDataRequestPolicy` |
| Expenses | No, **except the business owner** (small-business exception). | `ExpensePolicy` |
| Employee balance requests | No, **except the business owner**. | `BalanceRequestPolicy` |
| Purchase requests | No, **except the business owner**. | `Inventory::PurchaseRequestApproval` |
| Stock counts | No, **except the business owner**; recorded as an owner self-approval exception. | `StockCountPolicy`, `Inventory::StockCountApprover` |
| Standard Stock Issue | **Business setting** `stock_issue_self_approval`: `forbidden` (default) or `allowed`; changed only by the owner, audited. Quick Issue approves automatically by design. | `Inventory::StockIssueApproval`, `OrganizationAccess::StockIssueWorkflowSettings` |
| Stock transfers | **Owner: always.** Anyone else: **only with the dedicated `self_approve_stock_transfers` permission** (requires `approve_stock_transfers`; no warehouse scope of its own). Never inferred from `approve_stock_transfers` or `create_stock_transfers`. Otherwise a different authorized user approves. The approval audit entry records creator, submitter, approver and the self-approval basis (`owner` / `permission`). | `Inventory::StockTransferAuthorization.may_approve_own?` (approval service, `StockTransferPolicy#approve?`, approvals queue) |

5. **Web and API apply the same rule.** A workflow's rule lives in its policy or service, never in a controller, so
   every surface (web form, bulk action, import, API) reaches the same decision.

## Stock transfers — decided (DEC-1, 2026-12-15)

The earlier implementation (owner decision 2026-11-29) allowed any approver to approve their own transfer, and D-7's
wording differed. The owner resolved it on 2026-12-15 (DEC-1): the owner may always self-approve; anyone else needs the
dedicated `self_approve_stock_transfers` permission. Creating, approving and self-approving stay three separate
capabilities. A transfer is "one's own" when the approver created or submitted it.

## Consequences

- A business whose only approver for a "never" type is the creator needs a second approver. For payroll
  adjustments, that includes the owner (D-2).
- New approval workflows must state their self-approval rule in this table and enforce it in their policy or service.
  They must not reuse another type's rule implicitly.
- A future per-type configuration screen (D-7 product design) extends the Stock Issue pattern: one business setting
  per approval type, changed by the owner, audited. It never adds a global switch.

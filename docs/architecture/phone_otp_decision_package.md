# Phone sign-in — Phase A decision record

**For:** the owner. **Date:** 2026-12-21. **D-1…D-5 are APPROVED and Phase A is
CLOSED** (owner). Phase B was authorized later the same day; state: `phone_otp_implementation_plan.md` §0.
Details: [specification](phone_otp_sign_in.md), [security review](phone_otp_security_review.md),
[M-P1 proposal](phone_otp_migration_proposal.md), [implementation plan](phone_otp_implementation_plan.md).
**Basis:** reading code, schema and installed gems. No SQL, test or database was run.

## 1. Approved decisions (owner, 2026-12-21)

| # | Decision — **APPROVED** | Consequence | Alternative not chosen |
|---|---|---|---|
| **D-1** (SR-2) | Phone identity exists only inside the API request. No Warden or Devise calls. The HTML session cookie is never written by a phone-realm request. HTML password sign-in is unchanged. | HTML and phone identities are isolated by design; tests T73, T86–T92 and T98 must prove it before release | No safe design exists for the phone cookie; the alternative is Bearer tokens only |
| **D-2** (SR-28) | Cookie `__Host-wp_phone_session`: `Secure`, `Path=/`, no `Domain`, `HttpOnly`, `SameSite=Strict` | A subdomain cannot plant a session. HTML pages receive the cookie and ignore it | A compromised subdomain can put the attacker's account into a user's React app |
| **D-3** (SR-35) | Phone sign-in endpoints use the required exact Origin and Fetch Metadata, not the Rails session token | The phone flow never touches the HTML session. V1–V6 become essential | `GET /auth/csrf` during phone sign-in keeps a small chance of undoing an HTML logout |
| **D-4** (SR-25) | Foreign key from `phone_session_generation_events.business_id` to `businesses`, `ON DELETE NO ACTION` | A business with events cannot be deleted; history stays | Events could point to a missing business; the registry checker needs a new category |
| **D-5** (SR-21, SR-33) | A compatibility release before the migration and the feature; never roll back below it | A rollback keeps every business OFF and never shows the HTML user's data to the phone user | Rollback depends on operators following a procedure |

D-5 decides the sequence only. Building any release needs Phase B authorization.

**Mandatory conditions of D-3** (design and tests: [specification](phone_otp_sign_in.md) §2.11, §8.5):

1. Reject missing, `null`, malformed or untrusted `Origin` values.
2. Compare with the exact approved HTTPS origin; never trust the request `Host`.
3. Every cookie-authenticated phone API operation that needs CSRF protection.
4. Reject before any state change.
5. CORS alone is not a CSRF defence.
6. The interaction with Fetch Metadata and `SameSite` is documented exactly.
7. V1–V6 complete before any production deployment or activation.

## 2. Still open or pending

| Item | Needed before | Recommendation |
|---|---|---|
| **R25** user event retention (OPEN) | Enabling | Keep until the platform retention policy is decided; no period proposed |
| **R26** database privileges (OPEN) | Enabling in Production | Finish the database-roles work first |
| **R27** future triggers (OPEN) | M-P1 in Production | CI check, plus a catalog check after each migration |
| **SR-26** restore race in existing requests (OPEN) | Independent of phone sign-in | Plan as its own small security change |
| Q4 number formats (pending) | Enabling | Operator report |
| V1–V6 origin checks (pending) | **Any production deployment or activation** (D-3) | Operator |
| `www` redirect (pending) | Enabling in Production | Operator |
| M-P1: write, rehearse, Development, Production (**not authorized**) | Each step | Separate approvals; rehearsal first |

## 3. Architecture

Sequence diagram: [specification](phone_otp_sign_in.md) §8.4.5. In short:

1. At the start of the controller, the realm sees the phone cookie and tells Rails not to write the session cookie.
2. It checks the exact `Origin` first (writes), then the phone session in the database. Valid → the request acts as B. Invalid → `401`, never A.
3. The response can contain only the phone cookie. A late response therefore cannot undo an HTML logout.

## 4. Acceptance criteria

**To close Phase A (documentation):**

- [x] D-1 to D-5 decided and recorded.
- [x] SR-26, R25, R26, R27 kept open; Q4 and V1–V6 kept pending.
- [x] Decision register updated.

**To accept the implementation (later, Phase B; T1–T104 are planned only, none written or run):**

- [ ] All seven D-3 conditions hold (T4, T7–T9, T35, T36, T99).
- [ ] AC-ISO-1 to AC-ISO-6 hold; T1–T4, T73, T86–T92, T98–T102 pass, and every control shows the failure it should.
- [ ] No phone-realm response, successful or not, sets `_work_pulse_session` or `remember_user_token`.
- [ ] No Warden, `sign_in`, `sign_out` or `user_session` call in the phone realm (T89, T90).
- [ ] Specs of password, email, Google, Bearer and `/auth/logout` pass **unchanged**.
- [ ] `ApplicationController`, Devise, `Users::*`, HTML routes and views have no changes.

**To enable (later):** V1–V6 passed before the first production deployment; M-P1 rehearsed and run; all processes on the feature release; R26 decided; Q4 answered.

## 5. Unresolved risks

| Risk | State |
|---|---|
| SR-2 design is proved by reading only | Until the tests exist and pass |
| M-P1 SQL has never been parsed by PostgreSQL | Rehearsal is mandatory |
| Requests outside the phone realm can restore an HTML session after logout (SR-26, R34) | Existing; open |
| Script injected into a WorkPulse page can use the phone session (SR-12, R29) | Inherent to one shared origin |
| The database runtime role can bypass every trigger (SR-9, SR-29, R26) | Open |
| Event retention (R25) and future triggers (R27) | Open |
| Subdomain planting (SR-28), login CSRF (SR-35), rollback (SR-21, SR-33) | Closed in design (D-2, D-3, D-5); not implemented |
| Global OFF does not stop override-ON businesses (SR-31) | **Resolved 2026-12-24 (D4):** the global OFF stops every business |
| A code already queued can arrive after a disable; it cannot sign in (SR-24) | Documented residual |
| Q4 and V1–V6 not answered | Pending |

## 6. Status

**Phase A: CLOSED** (owner, 2026-12-21). **Phase B: NOT AUTHORIZED. M-P1 migration writing: NOT AUTHORIZED.** The SQL has not
been executed or validated by PostgreSQL.

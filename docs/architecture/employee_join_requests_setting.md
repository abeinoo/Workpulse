# Employee join requests: the business's setting (2026-12-28)

Whether employees can find a business in the 3asb directory **and send it a join request** is the
business's own operational decision. It is separate from the platform's technical prerequisites, and
the two are never mixed.

## 1. The business's decision

| | |
|---|---|
| Stored in | `businesses.settings["accept_join_requests"]` (JSON `true`; anything else is off) |
| Read through | `Business#accepts_join_requests?`, and **only** `OrganizationAccess::JoinRequestIntake.accepting?` decides |
| Written by | `OrganizationAccess::JoinRequestIntakeSetting` only: business row lock, fail-closed audit `join_request_intake_changed` with the value before and after |
| Protected | like `otp_flows` and the Stock Issue workflow keys: no other settings save can set, change or drop it (`Business#merge_settings_onto_stored`, `#drop_unauthorized_workflow_settings`) |
| Who | the owner, or an administrator `RegistrationRequestPolicy#manage_intake?` allows (= the registration link rights: `approve_employee_requests` + `view_all_employee_requests` over all branches) |
| UI | Settings → **Employee Join Requests** (for users who may open Settings), and the registration link page |
| Default | off. No existing business is switched on implicitly |

Switching it **off** creates, cancels or changes no join request. Requests already sent stay in Employee
Add Requests and are reviewed, approved and rejected exactly as before.

## 2. The platform's technical prerequisites

Owned by the platform, never shown to or changed by the business (`JoinRequestIntake.technically_ready?`):

- While directory contact verification is off (`RegistrationSubmission::DIRECTORY_CONTACT_VERIFICATION`,
  the current state), a directory request sends no message: **no prerequisite**.
- Once it is on, the applicant must receive a one-time code, so the OTP `registration` and
  `account_activation` switches and a live channel must be in place (`RegistrationSubmission.available?`).

The business's decision never switches an OTP flow, a messaging channel or an authentication policy.

## 3. Enforcement (server-side)

`JoinRequestIntake.accepting?` = active business **and** the business's decision **and** the technical
prerequisites. The same rule answers:

- `GET /api/v1/business_directory` → `accepting_requests` (the business stays listed when false);
- `POST /business_join_requests/validate`, `/submit`, and the code route `create` / `verify` → 422
  `business_rule_violation`, `details[].code = "join_request.not_accepting"` (submit re-reads the decision under
  a share lock of the business row, so nothing is created after a committed "off").

Join requests through a **registration link** keep their own rule (the OTP switches), unchanged.

## 4. Rollout note

The directory used to follow the OTP `registration` + `account_activation` switches. A business that had both
switched on (and a live channel) was listed as accepting; after this change it is not, until its owner turns the
setting on. Before deploying, list such businesses read-only in each environment:

```sql
SELECT id, name FROM businesses
WHERE active AND (settings::jsonb -> 'otp_flows' ->> 'registration') = 'true'
             AND (settings::jsonb -> 'otp_flows' ->> 'account_activation') = 'true';
```

Any change to their setting is a data decision for the owner, not part of the deploy.

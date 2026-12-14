# ADR: API contract, authentication and generated clients (React Web and React Native)

**Status:** Accepted (owner decisions D-4, D-5, D-6, 2026-12-13).
**Date:** 2026-12-14
**Related:** `docs/api/conventions.md`, `docs/api/authentication.md`, `docs/api/openapi.yaml`,
`docs/api/token-authentication-design.md` (PR #223), `spec/docs/openapi_spec.rb`.

## Context

The Rails application is the single source of truth for business rules, validation, authorization, tenant isolation,
approvals, calculations, state transitions and audit logging. Two clients will use `/api/v1`:

- **React Web**, served from the same origin as Rails.
- **The mobile app (React Native)**, which already uses the current endpoints.

The API has two response formats: the legacy `{ success, data }` / `{ success, message, errors }` envelope, and the
standard contract that controllers opt into with `standard_api_contract!`.

## Decision

### 1. Response compatibility (D-4)
- **Existing endpoints keep the legacy format.** The mobile app depends on it. No breaking change, and no bulk
  migration of old endpoints.
- **Every new endpoint uses the standard contract**: `standard_api_contract!`, `render_api_success` /
  `render_api_error`, `Api::Pagination`, `Api::ListQuery`, stable error `code`s and request ids.
- A legacy endpoint may move to the standard format only as a new, separately documented endpoint or version. Never in
  place.

### 2. Authentication
- **React Web:** the same-origin Devise **cookie session**. Every write sent by a browser carries the session's CSRF
  token (`X-CSRF-Token`): cookie writes since #242, and the API login since #245. The token rotates at sign-in (#246);
  the client reads a fresh one after login. There is no CORS: same origin by design.
- **React Native:** today the cookie session without browser headers. The **token realm** (`/api/v1/auth/tokens`,
  Bearer access and refresh tokens; PR #223) is implemented but stays **disabled** until the owner activates it. It is
  the intended long-term mechanism for native clients.
- **Devices:** biometric devices use their own static device token. It is never a user credential.

### 3. OpenAPI is the contract
- `docs/api/openapi.yaml` describes every `/api/v1` operation. `spec/docs/openapi_spec.rb` fails CI when a route and
  the document disagree.
- Every operation gets a **unique, stable `operationId`**. A CI check enforces it, and the id never changes once
  published.
- Request and response schemas describe the real payloads. Generic placeholders are replaced as each domain is
  completed.

### 4. Generated TypeScript client (D-5)
- The TypeScript client is **generated** from the OpenAPI document with a **pinned Node toolchain** in CI. It is
  never hand-written.
- Generation is deterministic. CI regenerates the client and fails when the committed output differs, so the
  contract and the client cannot drift.

### 5. Scope (D-6)
- **Laundry is in scope** for API completion.
- **Notifications are out of scope.** There is no notification domain; building one is a new product feature.
- Features that do not exist are **product gaps, not API gaps**: self-service password recovery, payslips, shift swaps
  and leave requests. The API program records them and does not invent them.

### 6. Rules every endpoint follows
- Authorization through the existing Pundit policies and scope helpers (`filter_by_data_scope`,
  `filter_by_branch_scope`). `Api::AuthorizationEnforcement` fails closed.
- The tenant always comes from the authenticated user or device, never from request parameters.
- Writes go through the existing domain services, never through controller logic.
- Money is sent as decimal strings. Times are ISO-8601 with offset. Business dates follow the business day.
- UI visibility (permissions returned to the client) is never an authorization boundary. Rails checks every action.

## Consequences

- The mobile app keeps working unchanged. React Web uses the standard contract for everything new.
- Each domain's API is complete only when it has a documented contract, correct authorization and tenant isolation, and
  request tests for success, unauthenticated, missing permission, out of scope and cross-business.

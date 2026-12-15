# @workpulse/api-client

Typed client for the Work Pulse `/api/v1`, **generated** from [`docs/api/openapi.yaml`](../../docs/api/openapi.yaml).
Decisions: [`docs/adr_api_contract_and_clients.md`](../../docs/adr_api_contract_and_clients.md).

- `src/schema.d.ts`: generated types (`paths`, `components`, `operations`). **Never edit it by hand.**
- `src/index.ts`: `createWorkPulseClient()`, an [`openapi-fetch`](https://openapi-ts.dev/openapi-fetch/) client set up
  for the same-origin cookie session and CSRF.

## Toolchain (pinned)

- Node: `.node-version` (22.x).
- Packages: exact versions in `package.json`, locked in `package-lock.json`.

```sh
cd clients/api-client
npm ci               # install exactly the locked versions
npm run generate     # regenerate src/schema.d.ts from docs/api/openapi.yaml
npm run typecheck    # tsc --noEmit
```

**When the API changes:** update `docs/api/openapi.yaml` (and `docs/api/operation_ids.txt` for a new operation), run
`npm run generate`, and commit `src/schema.d.ts` in the same PR. CI (the `lint` job) regenerates the file and fails
when it differs from the committed one.

## Using it from React Web (same origin)

```ts
import { createWorkPulseClient } from "@workpulse/api-client";

const api = createWorkPulseClient(); // same origin, cookie session, CSRF from <meta name="csrf-token">

const { data, error, response } = await api.GET("/api/v1/me");
if (data) {
  const me = data.data;           // standard envelope: { success, data, meta, request_id }
  me.access.permissions;          // effective permissions (UI hints only — Rails authorizes every action)
  me.business.timezone;           // business timezone, currency, locale, business date
}
```

### Session and CSRF

- Sign in with `POST /api/v1/auth/login`. In a browser, the request needs the CSRF token of the page's own session
  (`X-CSRF-Token`). The client sends it automatically for every non-GET request, using the `csrf-token` meta tag by
  default, or the `csrfToken` option.
- **The token rotates at sign-in.** Read a fresh token before the next write. Without a server-rendered page, get it
  from `GET /api/v1/auth/csrf` (`fetchCsrfToken()`), and pass it with the `csrfToken` option:

  ```ts
  let token = await fetchCsrfToken();
  const api = createWorkPulseClient({ csrfToken: () => token });
  await api.POST("/api/v1/auth/login", { body: { login, password } });
  token = await fetchCsrfToken(); // rotated at sign-in
  ```
- `401` means not signed in, or the session has expired. `403` means the action is not permitted, or the CSRF token is
  missing or invalid. The standard error body is `{ success: false, error: { code, message, details }, request_id }`.
- Legacy endpoints keep `{ success, data }` / `{ success, message, errors }`. Check each operation's schema.

### Values

- Money is a decimal **string**. Never parse it into a float for arithmetic.
- Times are ISO-8601 with offset. `business_date` is the business day, which is not the calendar date.
- Use `X-Request-Id` (also `request_id` in standard bodies) when reporting an error.

## React Native

The token realm (`/api/v1/auth/tokens`, Bearer access and refresh tokens) is implemented but **disabled** until the
owner activates it. Until then, native clients use the cookie session without browser headers. Pass a `baseUrl` and
your own headers through `openapi-fetch` options when needed.

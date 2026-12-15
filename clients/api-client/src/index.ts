// Typed client for the Work Pulse /api/v1, generated from docs/api/openapi.yaml.
//
// src/schema.d.ts is GENERATED (`npm run generate`) — never edit it by hand;
// CI regenerates it and fails when it differs from the committed file.
//
// Same-origin cookie session (docs/adr_api_contract_and_clients.md):
// - requests carry the session cookie (credentials: "same-origin");
// - every write sends the session's CSRF token in X-CSRF-Token. The token
//   rotates at sign-in: read it again after logging in.
import createClient, { type Middleware } from "openapi-fetch";
import type { paths } from "./schema";

export type { paths, components, operations } from "./schema";

export interface WorkPulseClientOptions {
  /** Base URL of the Rails app; "" (same origin) by default. */
  baseUrl?: string;
  /** Returns the current CSRF token (default: the csrf-token meta tag of the page). */
  csrfToken?: () => string | null | undefined;
}

const SAFE_METHODS = new Set(["GET", "HEAD", "OPTIONS"]);

export function csrfTokenFromMeta(): string | null {
  if (typeof document === "undefined") return null;
  return document.querySelector<HTMLMetaElement>('meta[name="csrf-token"]')?.content ?? null;
}

/**
 * Fetches the current session's CSRF token from GET /api/v1/auth/csrf (same
 * origin). Call it before logging in and again after — the token rotates at
 * sign-in. Returns null when the request fails.
 */
export async function fetchCsrfToken(baseUrl = ""): Promise<string | null> {
  const response = await fetch(`${baseUrl}/api/v1/auth/csrf`, {
    credentials: "same-origin",
    headers: { Accept: "application/json" },
  });
  if (!response.ok) return null;
  const body = (await response.json()) as { data?: { csrf_token?: string } };
  return body.data?.csrf_token ?? null;
}

export function createWorkPulseClient(options: WorkPulseClientOptions = {}) {
  const client = createClient<paths>({
    baseUrl: options.baseUrl ?? "",
    credentials: "same-origin",
    headers: { Accept: "application/json" },
  });

  const csrfToken = options.csrfToken ?? csrfTokenFromMeta;
  const csrf: Middleware = {
    onRequest({ request }) {
      if (!SAFE_METHODS.has(request.method.toUpperCase())) {
        const token = csrfToken();
        if (token) request.headers.set("X-CSRF-Token", token);
      }
      return request;
    },
  };
  client.use(csrf);
  return client;
}

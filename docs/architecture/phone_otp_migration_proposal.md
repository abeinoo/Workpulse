# Migration proposal M-P1: phone sign-in sessions, generations and audit events

**Status:** **Written and rehearsed** as `db/migrate/20261221100000_add_phone_sign_in_sessions_and_generations.rb` (owner
authorization of 2026-12-21). Rehearsed only on a disposable database (§12). **Not run on Development, shared E2E, Staging
or Production**; each needs separate owner approval.
**Consequence:** the feature code (plan §0, B1–B6) writes the new columns, so M-P1 must run before that code is deployed.
**Specification:** [`phone_otp_sign_in.md`](phone_otp_sign_in.md) §8.6.1–§8.6.4, §13.
**Security review:** [`phone_otp_security_review.md`](phone_otp_security_review.md).
**Owner review of 2026-12-21 (second pass):** the SQL was traced line by line against `db/schema.rb`; the defects found are
corrected below and listed in §11. The rehearsal (§12) then ran it unchanged.
**Baseline schema:** `db/schema.rb` at `6f79bde6` (`ActiveRecord::Schema[8.1]`, version `2026_12_19_100000`).
**Repository conventions followed:** [`otp_channel_fallback_migration_review.md`](otp_channel_fallback_migration_review.md)
(`disable_ddl_transaction!`, idempotent steps, `lock_timeout`, `NOT VALID` then `VALIDATE`, `CONCURRENTLY` with an
`indisvalid` check); functions and triggers reach `db/schema.rb` through
`config/initializers/schema_dumper_database_guards.rb`, which **already** dumps every user-defined function and trigger
of schema `public` (sorted, `pg_get_functiondef` / `pg_get_triggerdef`) — **no change to that initializer is needed**
(this corrects the earlier statement that it "must be extended").

## 1. Facts this proposal is built on (verified in the repository)

| Fact | Evidence |
|---|---|
| `api_sessions`: `credential_fingerprint` NOT NULL, `revoked_reason` with CHECK `api_sessions_revoked_reason_check` (9 values), `api_sessions_revocation_pair`, `api_sessions_device_platform_check`; FK `user_id → users ON DELETE CASCADE`, `revoked_by_id → users ON DELETE SET NULL`, `business_id → businesses`; index `(user_id, revoked_at)` | `db/schema.rb` `create_table "api_sessions"`, `add_foreign_key` lines |
| `verification_challenges`: `purpose`, `channel`, `decoy` NOT NULL; `status` CHECK; `cancel_reason` is a free `character varying` (no CHECK); `business_id → businesses` | `db/schema.rb` |
| `businesses`: `active boolean NOT NULL DEFAULT true`, `settings text` (JSON, `serialize :settings, coder: JSON`), `phone_country varchar(2)` with CHECK `^[A-Z]{2}$` | `db/schema.rb`, `app/models/business.rb:85` |
| The phone override is `settings["otp_flows"]["phone_sign_in"]` ∈ {`true`, `false`, absent}; non-Hash `otp_flows` counts as no overrides; `switched_on?` treats any non-`true` override as off | `app/models/business.rb:264-276`, `app/services/organization_access/identity/flags.rb:23-25` |
| `users`: `phone_number varchar` (UNIQUE), `phone_number_status` CHECK (`legacy`/`unverified`/`verified`/NULL), `active` | `db/schema.rb` |
| No trigger exists on `users`, `businesses`, `api_sessions`, `verification_challenges` (31 triggers, all on inventory/audit/warehouse tables) | `db/schema.rb` tail |
| A generic append-only function exists: `public.audit_append_only_guard()` (`RAISE … USING ERRCODE = 'restrict_violation'`) | `db/schema.rb` |
| `spec/models/durable_audit_database_guards_spec.rb` asserts the **exact** set of trigger names (`contain_exactly`) | spec line ~140 |
| Test and CI databases are built by **loading `db/schema.rb`**, which carries no data rows | `docs/architecture/database-roles-least-privilege.md` §1.2 |
| Migrations never run on container start; `bin/migrate` is the explicit, approved step; a production web server refuses to boot with pending migrations | `bin/docker-entrypoint`, `bin/migrate`, `lib/deployment/pending_migration_guard.rb` |
| Rails stores `datetime` as `timestamp(6) without time zone` in UTC | `db/schema.rb` (`t.datetime`) |
| `config.load_defaults 8.1`: `partial_inserts` is off (an `INSERT` sends every column, so `phone_session_generation = 1` from the schema default passes the insert guard) and `raise_on_assign_to_attr_readonly` is on (`attr_readonly` assignment raises); no `insert_all` / `upsert_all` writes `users` or `businesses` | `config/application.rb:12`; search of `app/`, `lib/` |

## 2. Schema changes (exact)

### 2.1 `api_sessions` (existing table)

| Column | Type | Null | Default | Notes |
|---|---|---|---|---|
| `sign_in_method` | `character varying` | yes | — | CHECK `api_sessions_sign_in_method_check`: `sign_in_method IS NULL OR sign_in_method = 'phone_otp'` |
| `transport` | `character varying` | **no** | `'bearer'` | CHECK `api_sessions_transport_check`: `transport IN ('bearer','cookie')`; CHECK `api_sessions_cookie_is_phone_only`: `transport = 'bearer' OR sign_in_method IS NOT DISTINCT FROM 'phone_otp'` (NULL-safe: with `=`, a `cookie` row with a NULL method evaluated to NULL and **passed**) |
| `feature_generation` | `bigint` | yes | — | see generation CHECKs |
| `business_generation` | `bigint` | yes | — | |
| `user_generation` | `bigint` | yes | — | |

Further constraints:

- `api_sessions_phone_generations_present`: `sign_in_method IS DISTINCT FROM 'phone_otp' OR (feature_generation IS NOT NULL AND business_generation IS NOT NULL AND user_generation IS NOT NULL)`
- `api_sessions_non_phone_generations_absent`: `sign_in_method IS NOT DISTINCT FROM 'phone_otp' OR (feature_generation IS NULL AND business_generation IS NULL AND user_generation IS NULL)`
- `api_sessions_generations_positive`: `COALESCE(feature_generation, 1) >= 1 AND COALESCE(business_generation, 1) >= 1 AND COALESCE(user_generation, 1) >= 1`
- `api_sessions_revoked_reason_check` **replaced** by the same list plus `contact_changed`, `business_deactivated`, `feature_disabled` (12 values).
- Partial index `index_api_sessions_live_phone_by_business` on `(business_id, id) WHERE sign_in_method = 'phone_otp' AND revoked_at IS NULL` (built `CONCURRENTLY`). Per-user revocation uses the existing `index_api_sessions_on_user_id_and_revoked_at`.
- Binding immutability trigger (§3.6): `sign_in_method`, `transport` and the three generations never change after insert.

**Existing rows:** `sign_in_method = NULL`, `transport = 'bearer'` (fast default, no rewrite), generations `NULL` →
every new CHECK holds; existing `revoked_reason` values are all in the new list. Nothing is rewritten.

Why two NULL-safe CHECKs rather than one equality: a CHECK passes when it evaluates to `NULL`, so
`(sign_in_method = 'phone_otp') = (…)` would accept a non-phone row with generations set. `IS [NOT] DISTINCT FROM`
avoids that.

### 2.2 `verification_challenges` (existing table)

| Column | Type | Null | Default |
|---|---|---|---|
| `feature_generation` | `bigint` | yes | — |
| `business_generation` | `bigint` | yes | — |
| `user_generation` | `bigint` | yes | — |

- `verification_challenges_phone_sign_in_generations`:
  `num_nonnulls(feature_generation, business_generation, user_generation) = CASE WHEN purpose = 'sign_in' AND channel IN ('sms','whatsapp') AND NOT decoy THEN 3 ELSE 0 END`
  (`purpose`, `channel`, `decoy` are NOT NULL, so the expression is never NULL. The earlier "left = all three present"
  form accepted a decoy or email row carrying one or two generations.)
  Real phone sign-in challenges must carry all three; every other challenge (email sign-in, other purposes, decoys)
  carries none.
- `verification_challenges_generations_positive`: as for `api_sessions`.
- `cancel_reason` gains the value `generation_changed` (free text column; **no constraint change**).
- Binding immutability trigger (§3.6).

**Existing rows:** generations `NULL`. The CHECK holds for every existing row **provided no non-decoy `sign_in`
challenge with channel `sms`/`whatsapp` exists**. `sign_in` was introduced by `20261219100000` for email sign-in only
(`EmailSignIn` issues `email` channel challenges), so none should exist; pre-check P3 (§6) confirms before `VALIDATE`.

### 2.3 `businesses` (existing table)

| Column | Type | Null | Default | Constraint |
|---|---|---|---|---|
| `phone_session_generation` | `bigint` | no | `1` | `businesses_phone_session_generation_positive`: `phone_session_generation >= 1` |

**Existing rows:** read `1` (fast default, no rewrite).

### 2.4 `users` (existing table)

| Column | Type | Null | Default | Constraint |
|---|---|---|---|---|
| `phone_session_generation` | `bigint` | no | `1` | `users_phone_session_generation_positive`: `phone_session_generation >= 1` |

**Existing rows:** read `1`.

### 2.5 `phone_sign_in_switch` (new)

| Column | Type | Null | Default | Constraint |
|---|---|---|---|---|
| `id` | `smallint` | no | — | PRIMARY KEY; CHECK `phone_sign_in_switch_singleton`: `id = 1` |
| `enabled` | `boolean` | no | `false` | |
| `generation` | `bigint` | no | — (set by trigger) | CHECK `phone_sign_in_switch_generation_positive`: `generation >= 1` |
| `changed_at` | `timestamp(6)` | no | — (set by trigger) | |

No foreign keys. Initialised by the migration with one row, **disabled**. Databases built from `db/schema.rb` (test,
CI, fresh setups) have **no row** — that state means "phone sign-in off" (fail closed); specs create it through a
helper.

### 2.6 `phone_sign_in_switch_events` (new, append-only)

| Column | Type | Null | Constraint |
|---|---|---|---|
| `id` | `bigserial` | no | PRIMARY KEY |
| `change` | `character varying` | no | CHECK `change IN ('initialized','enabled','disabled')` |
| `enabled_before` | `boolean` | yes | NULL only for `initialized` |
| `enabled_after` | `boolean` | no | |
| `generation_before` | `bigint` | yes | NULL only for `initialized` |
| `generation_after` | `bigint` | no | |
| `operator` | `character varying(100)` | no | |
| `actor_id` | `bigint` | yes | **no foreign key** (users are destroyed by `DeleteUser`) |
| `reason` | `text` | no | |
| `revoked_count` | `integer` | no | CHECK `>= 0` |
| `created_at` | `timestamp(6)` | no | |

CHECK `phone_sign_in_switch_events_shape` (every comparison NULL-safe; the first version accepted `enabled` / `disabled`
events with NULL "before" values, because a CHECK passes on NULL). It also restricts `change` to the three values:
`(change = 'initialized' AND enabled_before IS NULL AND generation_before IS NULL AND enabled_after = false AND revoked_count = 0)
 OR (change = 'enabled' AND enabled_before IS FALSE AND enabled_after AND generation_before IS NOT DISTINCT FROM generation_after AND revoked_count = 0)
 OR (change = 'disabled' AND enabled_before IS TRUE AND NOT enabled_after AND generation_before IS NOT NULL AND generation_after = generation_before + 1)`.

### 2.7 `phone_session_generation_events` (new, append-only; business generations)

| Column | Type | Null | Constraint |
|---|---|---|---|
| `id` | `bigserial` | no | PRIMARY KEY |
| `business_id` | `bigint` | no | **FOREIGN KEY → `businesses(id)` `ON DELETE NO ACTION`** (approved D-4, §2.7.1). Corrected: without it no category of the CI-enforced tenant registry accepts the table (`script/architecture/tenant_ownership.rb`: `direct` requires the key; `infrastructure` forbids a `business_id`). Consequence: a business with events cannot be deleted, like every other business-owned history table |
| `generation_before` | `bigint` | no | |
| `generation_after` | `bigint` | no | CHECK `generation_after = generation_before + 1` |
| `cause` | `character varying` | no | CHECK `cause IN ('business_deactivated','feature_disabled','phone_country_changed')` |
| `revoked_count` | `integer` | no | CHECK `>= 0` |
| `created_at` | `timestamp(6)` | no | |

Index `(business_id, created_at)`.

### 2.7.1 Business event foreign key [APPROVED D-4; SR-25]

**Audit retention first, registry second.** A key that could delete or alter history would be wrong, whatever the registry
says.

| `ON DELETE` | Effect on a business with events | Verdict |
|---|---|---|
| **`NO ACTION`** (proposed) | `DELETE` of the business fails; business and events stay | Keeps history |
| `RESTRICT` | Same; cannot be deferred | Equivalent; differs from the rest of the schema |
| `CASCADE` | Tries to delete events; the append-only trigger raises, so the `DELETE` fails. If the trigger were ever disabled, history would be destroyed | Unsafe |
| `SET NULL` / `SET DEFAULT` | Changes an append-only row and breaks NOT NULL | Impossible |

- **Can deleting a business delete or invalidate this history?** Not with `NO ACTION`: the deletion is refused.
- **Does it add a restriction?** Hardly. `audit_logs.business_id` already has the same key without `ON DELETE`
  (`db/schema.rb:3306`), so any business with an audit entry already cannot be deleted. No route or service deletes a
  business.
- **Is it necessary?** **Not for security or for writing events:** the trigger takes the id from the row being updated.
  It is useful for audit: without it a later deletion would leave events pointing at a business nobody can identify.
- **Registry:** `direct` requires a NOT NULL `business_id` and this key. `infrastructure` and `indirect` refuse a table
  with a `business_id`. Without the key the checker would need a new category. `docs/architecture/tenant-ownership.yml`
  must change together with `db/schema.rb`.
- **Cost:** a short lock on `businesses` when the table is created (covered by `lock_timeout`). Later inserts take a key
  lock on a row the same transaction already holds.
- **Consequence:** if full tenant deletion is ever required, it needs its own reviewed procedure that decides what happens
  to history. The key forces that decision.
- **Difference from user events:** `DeleteUser` really deletes users, so that table has no key (R25). Nothing deletes
  businesses.

**Decision (owner, 2026-12-21, D-4):** keep the key with explicit `ON DELETE NO ACTION`. Test T103 (planned).

### 2.8 `user_phone_session_generation_events` (new, append-only; owner-approved columns)

| Column | Type | Null | Constraint |
|---|---|---|---|
| `id` | `bigserial` | no | PRIMARY KEY |
| `user_id` | `bigint` | no | **no foreign key** |
| `generation_before` | `bigint` | no | |
| `generation_after` | `bigint` | no | CHECK `generation_after = generation_before + 1` |
| `cause` | `character varying` | no | CHECK `cause IN ('phone_number_changed','phone_number_removed','phone_trust_lost','phone_trust_gained')` |
| `revoked_count` | `integer` | no | CHECK `>= 0` |
| `created_at` | `timestamp(6)` | no | |

Index `(user_id, created_at)`. No phone number, digest, status, business, IP or actor column (owner decision).
Retention of rows of deleted accounts: **R25, open**.

### 2.9 Tenant-ownership registry (required, was missing)

`spec/architecture/tenant_ownership_registry_spec.rb` fails for any unclassified table. The M-P1 change must add to
`docs/architecture/tenant-ownership.yml`:

| Table | Category | Reason to record |
|---|---|---|
| `phone_session_generation_events` | `direct` | NOT NULL `business_id` with a foreign key |
| `phone_sign_in_switch`, `phone_sign_in_switch_events` | `infrastructure` | Platform-wide switch and its log; no business data |
| `user_phone_session_generation_events` | `infrastructure` | The owner-approved columns have no `business_id`, and `user_id` has no foreign key because `DeleteUser` destroys users, so `indirect` is refused by the checker. The reason must say so plainly; reads must always be scoped through the user. Adding a `business_id` would be a change of the approved column list (owner decision; not proposed) |

## 3. Proposed SQL — functions and triggers (executed only on the disposable database, §12)

All timestamps use `timezone('UTC', now())` (Rails stores UTC in `timestamp without time zone`; this is correct even
in a `psql` session that did not set `timezone`). `now()` is the transaction start time, so every row written by one
transaction carries the same instant.

### 3.1 Helpers

```sql
-- Phone override of a business settings document: 'true' | 'false' | 'absent' | 'unreadable'.
-- Mirrors Business#otp_flow_overrides + Flags.switched_on?: only JSON true means on.
CREATE OR REPLACE FUNCTION public.phone_sign_in_override(settings text)
  RETURNS text LANGUAGE plpgsql IMMUTABLE AS $$
DECLARE
  doc jsonb;
  flows jsonb;
  value jsonb;
BEGIN
  IF settings IS NULL OR btrim(settings) = '' THEN
    RETURN 'absent';
  END IF;
  BEGIN
    doc := settings::jsonb;
  EXCEPTION WHEN others THEN
    RETURN 'unreadable';
  END;
  IF jsonb_typeof(doc) <> 'object' THEN RETURN 'absent'; END IF;
  flows := doc -> 'otp_flows';
  IF flows IS NULL OR jsonb_typeof(flows) <> 'object' THEN RETURN 'absent'; END IF;
  value := flows -> 'phone_sign_in';
  IF value IS NULL OR value = 'null'::jsonb THEN RETURN 'absent'; END IF;
  IF value = 'true'::jsonb THEN RETURN 'true'; END IF;
  IF value = 'false'::jsonb THEN RETURN 'false'; END IF;
  RETURN 'unreadable';   -- any other value: not "on" (fail closed)
END;
$$;

-- Business transition → cause, or NULL. One cause per row update, by precedence.
CREATE OR REPLACE FUNCTION public.phone_session_business_cause(
    old_active boolean, new_active boolean, old_settings text, new_settings text,
    old_country text, new_country text)
  RETURNS text LANGUAGE plpgsql IMMUTABLE AS $$
DECLARE
  old_override text;
  new_override text;
BEGIN
  IF old_active AND NOT new_active THEN
    RETURN 'business_deactivated';
  END IF;
  IF new_settings IS DISTINCT FROM old_settings THEN
    old_override := public.phone_sign_in_override(old_settings);
    new_override := public.phone_sign_in_override(new_settings);
    -- Any override change to something other than JSON true can reduce availability
    -- (true→false, true→absent, absent→false); advancing on all of them is fail-closed.
    -- 'unreadable' always advances: Ruby can read documents jsonb refuses (for example a
    -- "\u0000" escape), so two unreadable versions may hide an on → off change.
    IF new_override = 'unreadable'
       OR (new_override IS DISTINCT FROM old_override AND new_override <> 'true') THEN
      RETURN 'feature_disabled';
    END IF;
  END IF;
  IF new_country IS DISTINCT FROM old_country THEN
    RETURN 'phone_country_changed';
  END IF;
  RETURN NULL;
END;
$$;

-- User transition → cause, or NULL. Trusted = legacy | verified; not trusted = unverified | NULL.
CREATE OR REPLACE FUNCTION public.phone_session_user_cause(
    old_phone text, new_phone text, old_status text, new_status text)
  RETURNS text LANGUAGE plpgsql IMMUTABLE AS $$
DECLARE
  old_trusted boolean := COALESCE(old_status IN ('legacy','verified'), false);
  new_trusted boolean := COALESCE(new_status IN ('legacy','verified'), false);
BEGIN
  IF new_phone IS DISTINCT FROM old_phone THEN
    IF NULLIF(btrim(new_phone), '') IS NULL AND NULLIF(btrim(old_phone), '') IS NOT NULL THEN
      RETURN 'phone_number_removed';
    END IF;
    RETURN 'phone_number_changed';
  END IF;
  IF old_trusted AND NOT new_trusted THEN RETURN 'phone_trust_lost'; END IF;
  IF new_trusted AND NOT old_trusted THEN RETURN 'phone_trust_gained'; END IF;
  RETURN NULL;   -- legacy↔verified, unverified↔NULL, no change
END;
$$;

-- Event rows may only be written by the record triggers (nested trigger depth ≥ 2).
CREATE OR REPLACE FUNCTION public.phone_session_event_insert_guard()
  RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  IF pg_trigger_depth() < 2 THEN
    RAISE EXCEPTION '% rows are written only by the database', TG_TABLE_NAME USING ERRCODE = 'restrict_violation';
  END IF;
  RETURN NEW;
END;
$$;
```

**Parser agreement with Ruby** (`Business#otp_flow_overrides`, `Flags.switched_on?`, `Coders::JSON.load`):

| Stored value | Ruby | SQL |
|---|---|---|
| column NULL / blank; top-level JSON `null`; no `otp_flows`; `otp_flows` not an object; key absent or JSON `null` | no override → global | `absent` |
| `true` | on | `true` |
| `false` | off | `false` |
| any other value (`"true"`, `1`, …) | off | `unreadable` (≠ `true`) |
| text neither can parse | `Business` raises on load → request fails (closed) | `unreadable` |
| text Ruby parses and jsonb refuses (`\u0000`, lone surrogates) | may be on or off | `unreadable` → **every** `settings` change advances `B` |

`IMMUTABLE` is correct for the three pure functions (output depends only on arguments). The `EXCEPTION` block in
`phone_sign_in_override` opens a subtransaction; it runs only when `settings` actually changed.

### 3.2 Global switch

```sql
CREATE OR REPLACE FUNCTION public.phone_sign_in_switch_before()
  RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  IF TG_OP = 'DELETE' THEN
    RAISE EXCEPTION 'phone_sign_in_switch cannot be deleted' USING ERRCODE = 'restrict_violation';
  END IF;

  IF TG_OP = 'INSERT' THEN
    IF NEW.generation IS NOT NULL THEN
      RAISE EXCEPTION 'phone_sign_in_switch.generation is maintained by the database' USING ERRCODE = 'check_violation';
    END IF;
    IF NEW.enabled THEN
      RAISE EXCEPTION 'phone_sign_in_switch starts disabled' USING ERRCODE = 'check_violation';
    END IF;
    -- Never reuse a value an existing phone challenge, session or event could carry.
    NEW.generation := GREATEST(
      (SELECT COALESCE(max(feature_generation), 0) FROM public.api_sessions),
      (SELECT COALESCE(max(feature_generation), 0) FROM public.verification_challenges),
      (SELECT COALESCE(max(generation_after), 0)   FROM public.phone_sign_in_switch_events)) + 1;
    NEW.changed_at := timezone('UTC', now());
    RETURN NEW;
  END IF;

  -- UPDATE: guard first, then advance.
  IF NEW.id IS DISTINCT FROM OLD.id OR NEW.generation IS DISTINCT FROM OLD.generation THEN
    RAISE EXCEPTION 'phone_sign_in_switch.generation is maintained by the database' USING ERRCODE = 'check_violation';
  END IF;
  IF OLD.enabled AND NOT NEW.enabled THEN
    NEW.generation := OLD.generation + 1;
  END IF;
  IF NEW.enabled IS DISTINCT FROM OLD.enabled THEN
    NEW.changed_at := timezone('UTC', now());
  ELSIF NEW.changed_at IS DISTINCT FROM OLD.changed_at THEN
    RAISE EXCEPTION 'phone_sign_in_switch.changed_at is maintained by the database' USING ERRCODE = 'check_violation';
  END IF;
  RETURN NEW;
END;
$$;

CREATE OR REPLACE FUNCTION public.phone_sign_in_switch_after()
  RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE
  who     text   := COALESCE(NULLIF(current_setting('workpulse.operator', true), ''), 'direct_sql');
  why     text   := COALESCE(NULLIF(current_setting('workpulse.change_reason', true), ''), 'not given');
  actor   bigint := CASE WHEN current_setting('workpulse.actor_id', true) ~ '^[0-9]{1,18}$'
                         THEN current_setting('workpulse.actor_id', true)::bigint END;
  revoked integer := 0;
  at      timestamp := timezone('UTC', now());
BEGIN
  IF TG_OP = 'INSERT' THEN
    INSERT INTO public.phone_sign_in_switch_events
      (change, enabled_before, enabled_after, generation_before, generation_after, operator, actor_id, reason, revoked_count, created_at)
    VALUES ('initialized', NULL, NEW.enabled, NULL, NEW.generation, left(who, 100), actor, why, 0, at);
    RETURN NULL;
  END IF;

  IF NEW.enabled IS NOT DISTINCT FROM OLD.enabled THEN
    RETURN NULL;                          -- no transition: no event
  END IF;

  IF NOT NEW.enabled THEN                 -- disabled: generation already advanced by the BEFORE trigger
    WITH doomed AS (
      SELECT id FROM public.api_sessions
       WHERE sign_in_method = 'phone_otp' AND revoked_at IS NULL
       ORDER BY id
         FOR UPDATE
    ), done AS (
      UPDATE public.api_sessions s
         SET revoked_at = at, revoked_reason = 'feature_disabled', updated_at = at
        FROM doomed
       WHERE s.id = doomed.id AND s.revoked_at IS NULL
      RETURNING 1
    )
    SELECT count(*) INTO revoked FROM done;
  END IF;

  INSERT INTO public.phone_sign_in_switch_events
    (change, enabled_before, enabled_after, generation_before, generation_after, operator, actor_id, reason, revoked_count, created_at)
  VALUES (CASE WHEN NEW.enabled THEN 'enabled' ELSE 'disabled' END, OLD.enabled, NEW.enabled,
          OLD.generation, NEW.generation, left(who, 100), actor, why, revoked, at);
  RETURN NULL;
END;
$$;

CREATE TRIGGER zz_phone_sign_in_switch_before
  BEFORE INSERT OR UPDATE OR DELETE ON public.phone_sign_in_switch
  FOR EACH ROW EXECUTE FUNCTION public.phone_sign_in_switch_before();
CREATE TRIGGER zz_phone_sign_in_switch_after
  AFTER INSERT OR UPDATE ON public.phone_sign_in_switch
  FOR EACH ROW EXECUTE FUNCTION public.phone_sign_in_switch_after();
```

`revoked_by_id` stays `NULL` on trigger revocations (the event row names the operator / actor); writing an
unverified `actor_id` into a foreign-keyed column could fail the disable.

### 3.3 Businesses

```sql
CREATE OR REPLACE FUNCTION public.businesses_phone_session_before()
  RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  IF TG_OP = 'INSERT' THEN
    IF NEW.phone_session_generation IS DISTINCT FROM 1 THEN
      RAISE EXCEPTION 'businesses.phone_session_generation starts at 1' USING ERRCODE = 'check_violation';
    END IF;
    RETURN NEW;
  END IF;
  -- Guard first: any write of the column by the statement or an earlier trigger is refused.
  IF NEW.phone_session_generation IS DISTINCT FROM OLD.phone_session_generation THEN
    RAISE EXCEPTION 'businesses.phone_session_generation is maintained by the database' USING ERRCODE = 'check_violation';
  END IF;
  IF public.phone_session_business_cause(OLD.active, NEW.active, OLD.settings, NEW.settings,
                                         OLD.phone_country, NEW.phone_country) IS NOT NULL THEN
    NEW.phone_session_generation := OLD.phone_session_generation + 1;   -- exactly once per row update
  END IF;
  RETURN NEW;
END;
$$;

CREATE OR REPLACE FUNCTION public.businesses_phone_session_after()
  RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE
  cause   text := public.phone_session_business_cause(OLD.active, NEW.active, OLD.settings, NEW.settings,
                                                      OLD.phone_country, NEW.phone_country);
  reason  text;
  revoked integer;
  at      timestamp := timezone('UTC', now());
BEGIN
  IF cause IS NULL THEN
    RAISE EXCEPTION 'phone session generation advanced without a cause' USING ERRCODE = 'internal_error';
  END IF;
  reason := CASE cause WHEN 'business_deactivated' THEN 'business_deactivated'
                       WHEN 'feature_disabled'     THEN 'feature_disabled'
                       ELSE 'contact_changed' END;
  WITH doomed AS (
    SELECT id FROM public.api_sessions
     WHERE business_id = NEW.id AND sign_in_method = 'phone_otp' AND revoked_at IS NULL
     ORDER BY id
       FOR UPDATE
  ), done AS (
    UPDATE public.api_sessions s SET revoked_at = at, revoked_reason = reason, updated_at = at
      FROM doomed WHERE s.id = doomed.id AND s.revoked_at IS NULL
    RETURNING 1
  )
  SELECT count(*) INTO revoked FROM done;

  INSERT INTO public.phone_session_generation_events
    (business_id, generation_before, generation_after, cause, revoked_count, created_at)
  VALUES (NEW.id, OLD.phone_session_generation, NEW.phone_session_generation, cause, revoked, at);
  RETURN NULL;
END;
$$;

CREATE TRIGGER zz_businesses_phone_session_before
  BEFORE INSERT OR UPDATE ON public.businesses
  FOR EACH ROW EXECUTE FUNCTION public.businesses_phone_session_before();
CREATE TRIGGER zz_businesses_phone_session_after
  AFTER UPDATE ON public.businesses
  FOR EACH ROW WHEN (NEW.phone_session_generation <> OLD.phone_session_generation)
  EXECUTE FUNCTION public.businesses_phone_session_after();
```

### 3.4 Users

```sql
CREATE OR REPLACE FUNCTION public.users_phone_session_before()
  RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  IF TG_OP = 'INSERT' THEN
    IF NEW.phone_session_generation IS DISTINCT FROM 1 THEN
      RAISE EXCEPTION 'users.phone_session_generation starts at 1' USING ERRCODE = 'check_violation';
    END IF;
    RETURN NEW;
  END IF;
  IF NEW.phone_session_generation IS DISTINCT FROM OLD.phone_session_generation THEN
    RAISE EXCEPTION 'users.phone_session_generation is maintained by the database' USING ERRCODE = 'check_violation';
  END IF;
  IF public.phone_session_user_cause(OLD.phone_number, NEW.phone_number,
                                     OLD.phone_number_status, NEW.phone_number_status) IS NOT NULL THEN
    NEW.phone_session_generation := OLD.phone_session_generation + 1;   -- exactly once per row update
  END IF;
  RETURN NEW;
END;
$$;

CREATE OR REPLACE FUNCTION public.users_phone_session_after()
  RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE
  cause   text := public.phone_session_user_cause(OLD.phone_number, NEW.phone_number,
                                                  OLD.phone_number_status, NEW.phone_number_status);
  revoked integer;
  at      timestamp := timezone('UTC', now());
BEGIN
  IF cause IS NULL THEN
    RAISE EXCEPTION 'phone session generation advanced without a cause' USING ERRCODE = 'internal_error';
  END IF;
  WITH doomed AS (
    SELECT id FROM public.api_sessions
     WHERE user_id = NEW.id AND sign_in_method = 'phone_otp' AND revoked_at IS NULL
     ORDER BY id
       FOR UPDATE
  ), done AS (
    UPDATE public.api_sessions s SET revoked_at = at, revoked_reason = 'contact_changed', updated_at = at
      FROM doomed WHERE s.id = doomed.id AND s.revoked_at IS NULL
    RETURNING 1
  )
  SELECT count(*) INTO revoked FROM done;

  INSERT INTO public.user_phone_session_generation_events
    (user_id, generation_before, generation_after, cause, revoked_count, created_at)
  VALUES (NEW.id, OLD.phone_session_generation, NEW.phone_session_generation, cause, revoked, at);
  RETURN NULL;
END;
$$;

CREATE TRIGGER zz_users_phone_session_before
  BEFORE INSERT OR UPDATE ON public.users
  FOR EACH ROW EXECUTE FUNCTION public.users_phone_session_before();
CREATE TRIGGER zz_users_phone_session_after
  AFTER UPDATE ON public.users
  FOR EACH ROW WHEN (NEW.phone_session_generation <> OLD.phone_session_generation)
  EXECUTE FUNCTION public.users_phone_session_after();
```

### 3.5 Event tables: append-only and insert-only-by-trigger

```sql
CREATE TRIGGER phone_sign_in_switch_events_append_only
  BEFORE UPDATE OR DELETE ON public.phone_sign_in_switch_events
  FOR EACH ROW EXECUTE FUNCTION public.audit_append_only_guard();
CREATE TRIGGER phone_sign_in_switch_events_insert_guard
  BEFORE INSERT ON public.phone_sign_in_switch_events
  FOR EACH ROW EXECUTE FUNCTION public.phone_session_event_insert_guard();
-- same two triggers for phone_session_generation_events and user_phone_session_generation_events
```

**Limit of the insert guard (SR-6, corrected claim).** `pg_trigger_depth() >= 2` stops accidental and plain direct
inserts. It is **not** a security boundary: a role holding `INSERT` on the event table and the default `TEMP` privilege
can create a trigger on its own temporary table whose function inserts the row, which reaches depth 2. Forged rows
pollute the audit trail; they never revive a session (validity reads the generation columns, not the events). The real
control is privileges (spec §8.12.2, R26).

`TRUNCATE` is **not** guarded by a trigger, consistently with every existing append-only table (no `TRUNCATE`
trigger exists in the schema, DB-7). Protection against `TRUNCATE` comes from the runtime role not holding the
`TRUNCATE` privilege (database-roles design §3; R26). A `BEFORE TRUNCATE` trigger is deliberately not proposed: the
two-connection test harnesses (`spec/support/otp_two_connections.rb`, `non_transactional_database.rb`) empty every
table with `TRUNCATE`.

### 3.6 Binding immutability on sessions and challenges

```sql
CREATE OR REPLACE FUNCTION public.phone_session_binding_immutable()
  RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  IF NEW.feature_generation  IS DISTINCT FROM OLD.feature_generation
  OR NEW.business_generation IS DISTINCT FROM OLD.business_generation
  OR NEW.user_generation     IS DISTINCT FROM OLD.user_generation
  OR (TG_TABLE_NAME = 'api_sessions'
      AND (to_jsonb(NEW) ->> 'sign_in_method' IS DISTINCT FROM to_jsonb(OLD) ->> 'sign_in_method'
        OR to_jsonb(NEW) ->> 'transport'      IS DISTINCT FROM to_jsonb(OLD) ->> 'transport')) THEN
    RAISE EXCEPTION '% phone sign-in binding is immutable', TG_TABLE_NAME USING ERRCODE = 'check_violation';
  END IF;
  RETURN NEW;
END;
$$;

CREATE TRIGGER zz_api_sessions_phone_binding_immutable
  BEFORE UPDATE ON public.api_sessions
  FOR EACH ROW EXECUTE FUNCTION public.phone_session_binding_immutable();
CREATE TRIGGER zz_verification_challenges_phone_binding_immutable
  BEFORE UPDATE ON public.verification_challenges
  FOR EACH ROW EXECUTE FUNCTION public.phone_session_binding_immutable();
```

(`to_jsonb` is used only because one function serves two tables with different columns; a per-table function is an
acceptable alternative for clarity. Cost: one row-to-JSON conversion per `api_sessions` update, which happen at most
once a minute per session and on revocation.)

### 3.7 Singleton initialisation

```sql
SET LOCAL workpulse.operator = 'migration M-P1';
SET LOCAL workpulse.change_reason = 'initial state: phone sign-in disabled';
INSERT INTO public.phone_sign_in_switch (id, enabled) VALUES (1, false)
  ON CONFLICT (id) DO NOTHING;
```

The `BEFORE INSERT` trigger sets `generation` (1 on a database without phone data) and `changed_at`; the `AFTER
INSERT` trigger writes the `initialized` event. `SET LOCAL` needs a transaction: this step runs in its own explicit
transaction block inside the migration (the migration otherwise uses `disable_ddl_transaction!`).

## 4. Proposed SQL — tables, columns, constraints, indexes (executed only on the disposable database, §12)

```sql
SET lock_timeout = '5s';

-- Step 1: new tables (the foreign key takes SHARE ROW EXCLUSIVE on businesses for an instant; empty table, no scan)
CREATE TABLE public.phone_sign_in_switch (
  id smallint PRIMARY KEY CONSTRAINT phone_sign_in_switch_singleton CHECK (id = 1),
  enabled boolean NOT NULL DEFAULT false,
  generation bigint NOT NULL CONSTRAINT phone_sign_in_switch_generation_positive CHECK (generation >= 1),
  changed_at timestamp(6) NOT NULL
);
CREATE TABLE public.phone_sign_in_switch_events (
  id bigserial PRIMARY KEY,
  change character varying NOT NULL,
  enabled_before boolean,
  enabled_after boolean NOT NULL,
  generation_before bigint,
  generation_after bigint NOT NULL,
  operator character varying(100) NOT NULL,
  actor_id bigint,
  reason text NOT NULL,
  revoked_count integer NOT NULL CONSTRAINT phone_sign_in_switch_events_revoked_count_check CHECK (revoked_count >= 0),
  created_at timestamp(6) NOT NULL,
  CONSTRAINT phone_sign_in_switch_events_shape CHECK (
    (change = 'initialized' AND enabled_before IS NULL AND generation_before IS NULL AND enabled_after = false AND revoked_count = 0)
 OR (change = 'enabled'  AND enabled_before IS FALSE AND enabled_after AND generation_before IS NOT DISTINCT FROM generation_after AND revoked_count = 0)
 OR (change = 'disabled' AND enabled_before IS TRUE AND NOT enabled_after AND generation_before IS NOT NULL AND generation_after = generation_before + 1))
);
CREATE TABLE public.phone_session_generation_events (
  id bigserial PRIMARY KEY,
  business_id bigint NOT NULL CONSTRAINT fk_phone_session_generation_events_business REFERENCES public.businesses (id) ON DELETE NO ACTION,
  generation_before bigint NOT NULL,
  generation_after bigint NOT NULL,
  cause character varying NOT NULL,
  revoked_count integer NOT NULL,
  created_at timestamp(6) NOT NULL,
  CONSTRAINT phone_session_generation_events_step CHECK (generation_after = generation_before + 1),
  CONSTRAINT phone_session_generation_events_cause_check
    CHECK (cause IN ('business_deactivated','feature_disabled','phone_country_changed')),
  CONSTRAINT phone_session_generation_events_revoked_count_check CHECK (revoked_count >= 0)
);
CREATE INDEX index_phone_session_generation_events_on_business_and_created
  ON public.phone_session_generation_events (business_id, created_at);
CREATE TABLE public.user_phone_session_generation_events (
  id bigserial PRIMARY KEY,
  user_id bigint NOT NULL,
  generation_before bigint NOT NULL,
  generation_after bigint NOT NULL,
  cause character varying NOT NULL,
  revoked_count integer NOT NULL,
  created_at timestamp(6) NOT NULL,
  CONSTRAINT user_phone_session_generation_events_step CHECK (generation_after = generation_before + 1),
  CONSTRAINT user_phone_session_generation_events_cause_check
    CHECK (cause IN ('phone_number_changed','phone_number_removed','phone_trust_lost','phone_trust_gained')),
  CONSTRAINT user_phone_session_generation_events_revoked_count_check CHECK (revoked_count >= 0)
);
CREATE INDEX index_user_phone_session_generation_events_on_user_and_created
  ON public.user_phone_session_generation_events (user_id, created_at);

-- Step 2: columns on existing tables (catalog-only; fast defaults, no rewrite on PostgreSQL ≥ 11)
ALTER TABLE public.api_sessions ADD COLUMN sign_in_method character varying;
ALTER TABLE public.api_sessions ADD COLUMN transport character varying DEFAULT 'bearer' NOT NULL;
ALTER TABLE public.api_sessions ADD COLUMN feature_generation bigint;
ALTER TABLE public.api_sessions ADD COLUMN business_generation bigint;
ALTER TABLE public.api_sessions ADD COLUMN user_generation bigint;
ALTER TABLE public.verification_challenges ADD COLUMN feature_generation bigint;
ALTER TABLE public.verification_challenges ADD COLUMN business_generation bigint;
ALTER TABLE public.verification_challenges ADD COLUMN user_generation bigint;
ALTER TABLE public.businesses ADD COLUMN phone_session_generation bigint DEFAULT 1 NOT NULL;
ALTER TABLE public.users ADD COLUMN phone_session_generation bigint DEFAULT 1 NOT NULL;

-- Step 3: constraints NOT VALID (catalog-only, no scan)
ALTER TABLE public.api_sessions ADD CONSTRAINT api_sessions_sign_in_method_check
  CHECK (sign_in_method IS NULL OR sign_in_method = 'phone_otp') NOT VALID;
ALTER TABLE public.api_sessions ADD CONSTRAINT api_sessions_transport_check
  CHECK (transport IN ('bearer','cookie')) NOT VALID;
ALTER TABLE public.api_sessions ADD CONSTRAINT api_sessions_cookie_is_phone_only
  CHECK (transport = 'bearer' OR sign_in_method IS NOT DISTINCT FROM 'phone_otp') NOT VALID;
ALTER TABLE public.api_sessions ADD CONSTRAINT api_sessions_phone_generations_present
  CHECK (sign_in_method IS DISTINCT FROM 'phone_otp'
         OR (feature_generation IS NOT NULL AND business_generation IS NOT NULL AND user_generation IS NOT NULL)) NOT VALID;
ALTER TABLE public.api_sessions ADD CONSTRAINT api_sessions_non_phone_generations_absent
  CHECK (sign_in_method IS NOT DISTINCT FROM 'phone_otp'
         OR (feature_generation IS NULL AND business_generation IS NULL AND user_generation IS NULL)) NOT VALID;
ALTER TABLE public.api_sessions ADD CONSTRAINT api_sessions_generations_positive
  CHECK (COALESCE(feature_generation, 1) >= 1 AND COALESCE(business_generation, 1) >= 1
         AND COALESCE(user_generation, 1) >= 1) NOT VALID;
ALTER TABLE public.verification_challenges ADD CONSTRAINT verification_challenges_phone_sign_in_generations
  CHECK (num_nonnulls(feature_generation, business_generation, user_generation)
         = CASE WHEN purpose = 'sign_in' AND channel IN ('sms','whatsapp') AND NOT decoy THEN 3 ELSE 0 END) NOT VALID;
ALTER TABLE public.verification_challenges ADD CONSTRAINT verification_challenges_generations_positive
  CHECK (COALESCE(feature_generation, 1) >= 1 AND COALESCE(business_generation, 1) >= 1
         AND COALESCE(user_generation, 1) >= 1) NOT VALID;
ALTER TABLE public.businesses ADD CONSTRAINT businesses_phone_session_generation_positive
  CHECK (phone_session_generation >= 1) NOT VALID;
ALTER TABLE public.users ADD CONSTRAINT users_phone_session_generation_positive
  CHECK (phone_session_generation >= 1) NOT VALID;

-- Step 4: revoked-reason list (one transaction: drop + add, so no window without a constraint)
BEGIN;
ALTER TABLE public.api_sessions DROP CONSTRAINT api_sessions_revoked_reason_check;
ALTER TABLE public.api_sessions ADD CONSTRAINT api_sessions_revoked_reason_check
  CHECK (revoked_reason IS NULL OR revoked_reason IN ('logout','logout_all','admin_revoked','refresh_reuse',
         'password_changed','deactivated','deleted','session_limit','replaced_by_login',
         'contact_changed','business_deactivated','feature_disabled')) NOT VALID;
COMMIT;
RESET lock_timeout;

-- Step 5: validation (SHARE UPDATE EXCLUSIVE; reads and writes continue)
ALTER TABLE public.api_sessions VALIDATE CONSTRAINT api_sessions_sign_in_method_check;
ALTER TABLE public.api_sessions VALIDATE CONSTRAINT api_sessions_transport_check;
ALTER TABLE public.api_sessions VALIDATE CONSTRAINT api_sessions_cookie_is_phone_only;
ALTER TABLE public.api_sessions VALIDATE CONSTRAINT api_sessions_phone_generations_present;
ALTER TABLE public.api_sessions VALIDATE CONSTRAINT api_sessions_non_phone_generations_absent;
ALTER TABLE public.api_sessions VALIDATE CONSTRAINT api_sessions_generations_positive;
ALTER TABLE public.api_sessions VALIDATE CONSTRAINT api_sessions_revoked_reason_check;
ALTER TABLE public.verification_challenges VALIDATE CONSTRAINT verification_challenges_phone_sign_in_generations;
ALTER TABLE public.verification_challenges VALIDATE CONSTRAINT verification_challenges_generations_positive;
ALTER TABLE public.businesses VALIDATE CONSTRAINT businesses_phone_session_generation_positive;
ALTER TABLE public.users VALIDATE CONSTRAINT users_phone_session_generation_positive;

-- Step 6: partial index, CONCURRENTLY (outside any transaction), then an indisvalid check
CREATE INDEX CONCURRENTLY index_api_sessions_live_phone_by_business
  ON public.api_sessions (business_id, id) WHERE sign_in_method = 'phone_otp' AND revoked_at IS NULL;

-- Step 7: functions (§3.1–§3.6), then triggers.
-- lock_timeout was RESET after Step 4 and MUST be set again here: a CREATE TRIGGER waiting for its lock on users or
-- businesses blocks every later write to that table.
SET lock_timeout = '5s';
-- One transaction per table, so a table never has its BEFORE trigger without its AFTER trigger (a generation would
-- advance with no event and no revocation). Order: the three event tables → the switch → api_sessions →
-- verification_challenges → businesses → users.
BEGIN;  -- e.g. users: both triggers or neither
--   CREATE TRIGGER zz_users_phone_session_before …; CREATE TRIGGER zz_users_phone_session_after …;
COMMIT;
RESET lock_timeout;
-- Step 8: singleton initialisation (§3.7), last.
```

The Rails migration expresses Steps 1–4 and 7–8 with `execute` and the idempotency checks of the repository pattern
(catalog lookups in `pg_constraint`, `pg_index`, `pg_trigger`, `pg_proc` before each step), uses
`disable_ddl_transaction!`, and re-raises on an `INVALID` concurrent index after dropping it. The proposed split is
**one migration file** (as `20261216100000`), because every step is idempotent and re-runnable; a split into three
files (DDL, `VALIDATE`, triggers) is an acceptable alternative if the owner prefers separate approval points.

## 5. Existing data preservation

| Data | Effect |
|---|---|
| `api_sessions` rows | Gain `transport = 'bearer'` (catalog default, not rewritten) and NULL `sign_in_method` / generations. Validate as today: the Bearer authenticator requires `transport = 'bearer'` (true for all), password fingerprint unchanged. No row revoked or modified. |
| `api_access_tokens`, `api_refresh_tokens` | Untouched. |
| `verification_challenges` rows | Gain NULL generations. Open challenges of every purpose continue unchanged (only real phone `sign_in` challenges need generations, and none exist — pre-check P3). |
| `businesses`, `users` rows | Read `phone_session_generation = 1`. No `UPDATE` is run on them by the migration, so **no trigger fires and no event row is created** for existing data. History of phone or override changes **before** installation is not reconstructed (the events start at installation). |
| `revoked_reason` values | All 9 existing values remain valid. |
| Switch | One row, `enabled = false`, generation 1 (or above every existing value), one `initialized` event. Phone sign-in remains unavailable until an operator enables it. |
| Deleted data | **None.** No row is deleted, rewritten or backfilled. |

## 6. Pre-checks and verification queries (read-only; for the operator; NOT RUN)

```sql
-- P1: sizes (decide the maintenance window; measure on a recent copy first, then Production with approval)
SELECT c.relname, c.reltuples::bigint AS approx_rows,
       pg_size_pretty(pg_total_relation_size(c.oid)) AS total_size
  FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
 WHERE n.nspname = 'public'
   AND c.relname IN ('users','businesses','api_sessions','api_access_tokens','verification_challenges');
-- P2: long transactions that would hold the migration's lock_timeout
SELECT pid, state, xact_start, left(query, 80) FROM pg_stat_activity
 WHERE xact_start < now() - interval '1 minute' AND state <> 'idle';
-- P3: rows that would fail the challenge CHECK (expected 0)
SELECT count(*) FROM verification_challenges
 WHERE purpose = 'sign_in' AND channel IN ('sms','whatsapp') AND decoy = false;
-- P4: server version (fast defaults need ≥ 11; Production compose image is 16)
SHOW server_version;
-- P5: existing triggers on the four tables (expected none)
SELECT c.relname, t.tgname FROM pg_trigger t JOIN pg_class c ON c.oid = t.tgrelid
 WHERE NOT t.tgisinternal AND c.relname IN ('users','businesses','api_sessions','verification_challenges');
-- V-after: every new constraint validated, index valid, triggers present and enabled, switch disabled
SELECT conname, convalidated FROM pg_constraint WHERE conname LIKE '%phone%' OR conname LIKE 'api_sessions_%';
SELECT indexrelid::regclass, indisvalid FROM pg_index WHERE indexrelid = 'index_api_sessions_live_phone_by_business'::regclass;
SELECT tgrelid::regclass, tgname, tgenabled FROM pg_trigger WHERE tgname LIKE 'zz\_%' OR tgname LIKE '%phone%';
SELECT enabled, generation FROM phone_sign_in_switch;
```

**Table sizes are not known to this work.** No database was queried (owner instruction). The local Development
database is not representative and was not read either. P1 must be measured before scheduling.

## 7. Lock and production impact

| Statement | Lock | Blocks | Scans / rewrites | Duration driver | In a transaction? |
|---|---|---|---|---|---|
| `CREATE TABLE` (4 new) | none on existing tables, except `SHARE ROW EXCLUSIVE` on `businesses` for the event foreign key | writes to `businesses`, for an instant | no | catalog | yes |
| `ADD COLUMN` nullable / constant default | `ACCESS EXCLUSIVE` on the table | reads **and** writes, while waiting and while held | **no** scan, **no** rewrite (PG ≥ 11 fast default) | lock wait behind long transactions (bounded by `lock_timeout = 5s`, then retry) | yes |
| `ADD CONSTRAINT … NOT VALID` | `ACCESS EXCLUSIVE` (CHECK) | reads and writes, briefly | no | lock wait | yes |
| `DROP CONSTRAINT` + `ADD … NOT VALID` (reasons) | `ACCESS EXCLUSIVE` on `api_sessions` | reads and writes, briefly | no | lock wait | **must** share one transaction |
| `VALIDATE CONSTRAINT` | `SHARE UPDATE EXCLUSIVE` | other DDL, `VACUUM`; **not** reads or writes | full scan of the table | table size (`users`, `verification_challenges`, `api_sessions`) | yes |
| `CREATE INDEX CONCURRENTLY` (partial) | `SHARE UPDATE EXCLUSIVE` | other DDL; not reads or writes | two scans of `api_sessions`; waits for older transactions | table size, concurrent transactions | **no** (outside a transaction) |
| `CREATE FUNCTION` | none on tables | nothing | no | catalog | yes |
| `CREATE TRIGGER` | `SHARE ROW EXCLUSIVE` on the table | **writes** (reads continue), briefly | no | lock wait | yes |
| Singleton `INSERT` | row | nothing | scans `api_sessions` / `verification_challenges` for `max(feature_generation)` (all NULL at migration time) | table size (one sequential scan each, once) | yes (explicit block) |

**Production behaviour after installation (every update of `users` / `businesses`):** one extra `BEFORE` row
trigger (a few comparisons; JSON parsing only when `settings` changed) and, only on a qualifying change, one `AFTER`
trigger (indexed `UPDATE` of at most that user's / business's live phone sessions and one event insert). Updates of
`api_sessions` / `verification_challenges` run one comparison trigger. Expected overhead is small; it is measured in
Phase C by a benchmark spec on the test database (not Production).

**Old code running during the migration (was missing).** Rails prepared statements are on (`config/database.yml` does
not disable them). After `ADD COLUMN`, a cached `SELECT "users".*` plan is refused once per connection: outside a
transaction Rails retries transparently; **inside** a transaction it raises `PreparedStatementCacheExpired`
(`postgresql/database_statements.rb:134-146`) and that request fails. Expect a short burst of such errors on
`users`, `businesses`, `api_sessions` and `verification_challenges`; run in a low-traffic window, or restart web right
after (operator step, separate approval).

**A trigger defect would block ordinary work.** The triggers run on every `users` / `businesses` update, including
employee edits and Devise writes. The rehearsal must therefore include the existing `User` and `Business` model and
request specs, and the forward-fix migration path (§8 C) must be ready before Production.

**Deployment coupling:** the migration is **additive** and safe to run before the Phase B code: old code never
writes the new columns, and the triggers only act on phone sessions, which old code cannot create. The pending
migration boot guard means the new code cannot serve before `bin/migrate` has run.

## 8. Rollback

| Situation | Rollback | Why |
|---|---|---|
| **A. Migration applied, Phase B code not deployed, switch never enabled, no phone challenge or session exists, only the `initialized` event exists** | `down` is safe: drop triggers, functions, the index, constraints, columns and the four new tables, restore the 9-value reason CHECK. The only evidence destroyed is the single `initialized` event of a feature that never ran; the `down` refuses (raises) if **any** other event row, phone session or phone challenge exists. | Nothing depended on the objects. **State A is short-lived:** the triggers are live from installation, so the first employee phone edit or business deactivation writes an event and moves the database to state C, even if phone sign-in is never enabled. `down` must run in one transaction and take `ACCESS EXCLUSIVE` on the five affected tables **before** checking for events, sessions and challenges, or a row could appear between the check and the drop. |
| **B. Phone sessions or challenges exist (switch used at least once)** | **Forward-only.** Disable the switch (`otp:phone_sign_in:global[off]`): every phone session is revoked and recorded, the generation advances. Roll the **code** back if needed; keep the schema. | Dropping the columns would erase the bindings and the revocation records; restoring the 9-value reason CHECK is impossible once a row holds a new reason (it would fail `VALIDATE`), and rewriting those reasons would falsify history. |
| **C. Generation events exist (any business/user change after installation)** | **Forward-only.** Keep the event tables and triggers. If the triggers themselves must be stopped (e.g. a defect), the owner-approved recovery is a **new forward migration** that replaces a function body (`CREATE OR REPLACE FUNCTION`); never `DROP` of the event tables, never a lower generation. | Events are append-only audit evidence (owner decision); generations must never decrease (R15). |
| **D. Switch enabled at least once** | As B. | A switch row with history cannot be removed: the generation floor and the events are the guarantee that old sessions never revive. |

**Code rollback after phone sessions exist** fails closed without schema changes: the pre-Phase-B authenticator
compares `credential_fingerprint` with the password fingerprint, and phone sessions store the phone fingerprint
variant (spec §8.6.1), so their Bearer tokens are refused; the old code has no cookie authenticator, so the phone
cookie is ignored.

**Code rollback can silently lose a business's explicit OFF (found in this review).** `otp_flow_overrides` keeps only
the flows listed in `Flags::FLOWS`, and `assign_otp_flow_override` writes that filtered hash back
(`app/models/business.rb:266-276`). Code without `phone_sign_in` in `FLOWS` therefore **deletes** the phone override the
next time any other OTP flow is set for that business. For a business that was OFF, that means "use the global value":
after rolling forward with the global switch on, it would be ON. Required procedure: (1) the global switch is off before
any code rollback; (2) before enabling it again, compare current overrides with the audited `otp_flow_changed` entries.
Approved prevention (D-5): the compatibility release of [plan](phone_otp_implementation_plan.md) §4.1, which keeps
the key and also refuses the phone cookie, so a one-release rollback neither loses an OFF nor falls back to the HTML user
(SR-33).

**Forward-only recovery tools:** disable switch; `CREATE OR REPLACE FUNCTION` fix migration; administrative revocation
(`Revoker`) of individual sessions. Never: deleting events, lowering a generation, re-enabling a revoked session.

## 9. Migration sequencing (proposed)

0. **The compatibility release runs in Production first (D-5, [plan](phone_otp_implementation_plan.md) §4.1), after V1–V6
   (D-3).** No rollback below it afterwards.
1. **Owner approvals:** this package; the M-P1 migration file review; Development execution; Production execution
   (separate).
2. **Prerequisites:** P1–P5 measured; a verified backup (`docs/rollback_strategy.md`); a maintenance window sized
   from P1 for the `VALIDATE` and `CONCURRENTLY` scans; no long transactions (P2).
3. **Order inside the migration:** Step 1 tables → Step 2 columns → Step 3 `NOT VALID` constraints → Step 4 reason
   CHECK swap → Step 5 `VALIDATE` → Step 6 concurrent index (+ `indisvalid` check) → Step 7 functions, then triggers
   in the stated order → Step 8 singleton → V-after queries.
4. **Disposable-database rehearsal first — mandatory gate; nothing before it proves the SQL parses** (as `20261216100000`): run `up`, `down` (state A), `up` again on a
   throw-away test database; capture the SQL log into this document; run the M-P1 migration spec.
5. **Development** only after approval; **Production** only after its own approval, through `bin/migrate`.
6. **Phase B code** deploys after the migration, with the switch disabled; enabling is a separate owner decision
   (V1–V6 were already completed in step 0).

## 10. Tests for the migration (Phase C)

`spec/db/phone_otp_sessions_migration_spec.rb` (pattern: `spec/db/add_token_digest_to_biometric_devices_migration_spec.rb`
— real `up` / `down` inside the example transaction, index built plainly there):

- `up` from the pre-migration schema: columns, defaults, constraints (validated), index, functions, triggers
  (exact names, row-level, not column-restricted), singleton disabled with one `initialized` event.
- Existing rows: sessions validate as Bearer; challenges of every purpose unchanged; users/businesses read 1; no
  event rows besides `initialized`.
- `down` in state A succeeds and restores the 9-value CHECK; `down` raises when any phone session, phone challenge
  or non-initial event exists.
- Re-run of `up` is a no-op.
- `spec/models/durable_audit_database_guards_spec.rb`'s exact trigger list **must be updated** with the new trigger
  names (it uses `contain_exactly`).
- Trigger behaviour specs: spec §8.13 T50–T71 and T72–T80.
- Review additions: every CHECK is probed with NULL and partial values (T81); every table's trigger pair appears in one
  transaction, and `lock_timeout` is active for Step 7 (T84); the tenant registry spec passes with §2.9 (T85); an
  unreadable-to-unreadable `settings` change advances `B` (T82); the existing `User` / `Business` specs pass with the
  triggers installed.

## 11. Findings of the owner review (second pass, 2026-12-21)

Traced: table and column names, types, nullability, defaults, existing CHECKs, indexes, foreign keys, absence of
triggers on the four tables, trigger return values, `OLD` / `NEW` use, transition detection, transaction boundaries, lock
order, scans, rollback.

| # | Severity | Defect in the earlier text | Status |
|---|---|---|---|
| M1 | Medium | `api_sessions_cookie_is_phone_only` accepted `transport = 'cookie'` with a NULL method, a cookie session that no generation check would cover | Corrected (§2.1, §4) |
| M2 | Low | The challenge CHECK accepted partially filled generations on decoy / other rows | Corrected (§2.2, §4) |
| M3 | Low | The switch-event shape CHECK accepted NULL "before" values | Corrected (§2.6, §4) |
| M4 | Medium | Two unreadable `settings` versions counted as "no change", so on → off → on could revive sessions | Corrected (§3.1) |
| M5 | Medium | `CREATE TRIGGER` on `users` / `businesses` ran without `lock_timeout` | Corrected (§4 Step 7) |
| M6 | Medium | BEFORE and AFTER triggers were committed separately: a window with increments but no events | Corrected (§4 Step 7) |
| M7 | Medium (blocks CI) | New tables were not in the tenant registry, and the business event table fitted no category | Corrected (§2.7, §2.9) |
| M8 | Medium | A code rollback can drop a business's explicit OFF | Procedure documented (§8); owner may choose the two-release prevention |
| M9 | Low | Prepared-statement errors in old processes and the short life of rollback state A were not stated | Documented (§7, §8) |
| M10 | Medium | The insert guard was described as preventing forgery | Claim corrected (§3.5); real control is R26 (open) |

**Checked and found correct (by reading; PostgreSQL behaviour as documented, not exercised):** `BEFORE` functions return
`NEW` and `AFTER` functions return `NULL`; the guard compares before the trigger's own assignment; one assignment per
row; `AFTER … WHEN (NEW.gen <> OLD.gen)` with NOT NULL columns; each statement inside the volatile functions takes a new
READ COMMITTED snapshot, so rows committed while the trigger waited are seen; the revocation re-checks
`revoked_at IS NULL`; the reason list equals the nine current values plus three; fast defaults need no rewrite on
PostgreSQL 16 (`docker-compose.yml:14`, CI image); identifiers are at most 62 bytes; the concurrent index is outside a
transaction. The `max(feature_generation)` scans happen only when the switch row is inserted.

**Assumptions:** table sizes, long-running transactions, live server version and live triggers (P1–P5, not run).

## 12. Disposable-database rehearsal (2026-12-21)

**Database.** A new PostgreSQL cluster created for this rehearsal, on its own port and data directory:

| Check | Value |
|---|---|
| Version | PostgreSQL 16.14 (macOS x86_64 build; Production and CI use the `postgres:16` images) |
| Address | `127.0.0.1:5499`, no Unix socket, `cluster_name = phone-otp-throwaway-rehearsal` |
| Data directory | a temporary directory outside the repository, created empty by `initdb` |
| Difference from the shared local server | that one is PostgreSQL 14 on port 5432 with `/usr/local/var/postgresql@14`; it was not connected to |
| Rails connection | `inet_server_port()`, `data_directory` and `cluster_name` read through Rails before the first write; all matched |
| Data | synthetic only: 3 businesses, 9 users in every trust state, 9 Bearer sessions, 4 challenges; then 200,000 users and 200,000 sessions for timing |

**Results.**

| Step | Result |
|---|---|
| `up` | Every statement ran as written in §3 and §4; **no SQL correction was needed**. 0.08 s |
| Existing rows | Every pre-existing column of `users`, `businesses`, `api_sessions`, both token tables and `verification_challenges` unchanged, including `xmin` and `ctid`: no row was rewritten. No table file changed (`relfilenode`) |
| Catalog | all constraints validated, index valid, 11 functions, 14 triggers, switch disabled at generation 1 with one `initialized` event, no other event |
| `db/schema.rb` | a database loaded from it has the same columns, indexes, functions and triggers as the migrated one, and the same constraints except for the position of type casts |
| `down` in state A | catalog and rows as before `up` (same cast remark). 0.03 s |
| `down` after one employee phone edit | refused, nothing removed. **State A ends with the first phone edit**, as §8 says |
| `down` with a phone session, after enable and disable | refused. The disable advanced the generation 1 → 2 and revoked the session (`feature_disabled`) |
| Blocked lock | another transaction held `users`: `ADD COLUMN` stopped after 5 s with `LockWaitTimeout`, the version was not recorded, finished steps stayed. A plain rerun completed with the same catalog |
| Timing at 200,000 users and 200,000 sessions (79 MB, 64 MB) | whole migration 0.48–0.50 s; each `VALIDATE` 0.02–0.05 s; concurrent index 0.06 s; switch row 0.04 s |
| Trigger cost | about 5 µs per updated `users` row (1,000-row update: about 5 ms of 60–70 ms) |
| Errors | none, apart from the deliberate lock timeout and the refused statements |

**Limits.** Local disk with `fsync` off, no concurrent traffic: the times show that nothing is unexpectedly slow, not how
long Production takes. P1–P5 remain to be measured there.

**Repeatable checks:** `spec/db/phone_otp_sessions_migration_spec.rb` (up, down, rerun, refusal, lock timeout) and
`spec/models/phone_session_generation_triggers_spec.rb` (triggers, constraints, failures, order).

## 13. Review of the merged migration file and Production readiness (2026-12-22)

**Scope.** The file as merged to `main` (`db/migrate/20261221100000_add_phone_sign_in_sessions_and_generations.rb`,
655 lines, added by #294 `372ddb84`; unchanged since). It was committed after the §12 rehearsal, so it was rehearsed again
here. **It has not been run on Development, the shared E2E database, Staging or Production.**

### 13.1 Rehearsal of the merged file

New database `mp1_review_20261222` on the throw-away cluster of §12 (PostgreSQL 16.14, `127.0.0.1:5499`,
`cluster_name = phone-otp-throwaway-rehearsal`; isolation checked through Rails before the first write). Schema loaded
from `08a1318e` (the compatibility release, last migration `20261219100000`), then synthetic data: 20 businesses,
200,000 users (70 MB), 200,000 Bearer sessions (51 MB), 1,667 challenges.

| Run | Result |
|---|---|
| `up` while another transaction held a row lock on `users` | `LockWaitTimeout` after 5 s at the first `ADD COLUMN`; four new tables already created; version not recorded; rerunnable |
| `up` | 0.397 s. Existing rows unchanged (values, `xmin`, `ctid`); no `relfilenode` changed (no rewrite). 39 columns (new tables included), 26 constraints all validated, `revoked_reason_check` replaced, 7 indexes valid, 11 functions, 14 triggers enabled, switch `enabled = false`, `generation = 1` with one `initialized` event ("migration M-P1"); every business and user generation 1; every existing session `transport = bearer`, `method` null |
| `up` again | 0.06 s, nothing changed |
| `down` in state A | 0.087 s; catalog as before `up` except the text of `revoked_reason_check` (casts and parentheses only, same values) |
| `down` after one phone edit | refused (`IrreversibleMigration`): event `phone_number_changed` 1 → 2 recorded; nothing removed |
| Trigger cost | 10,000-row `users` update 397.5 ms with triggers against 361.7 ms without (about 3.6 µs per row) |
| Slowest statements | concurrent index 52.7 ms; `VALIDATE` on `users` 42 ms; `api_sessions` `VALIDATE`s 27–33 ms; switch insert 29.7 ms |

### 13.2 SQL review

| Area | Finding |
|---|---|
| Columns | Constant defaults only (`ADD COLUMN … DEFAULT const NOT NULL`): metadata-only on PostgreSQL ≥ 11, no table rewrite (confirmed by `relfilenode`) |
| Constraints | Added `NOT VALID` under the 5 s lock timeout, then `VALIDATE` outside it. `VALIDATE` takes `SHARE UPDATE EXCLUSIVE`: reads and writes continue, but it scans the table and waits, **without a timeout**, behind any conflicting DDL or `VACUUM FULL` |
| Index | `CREATE INDEX CONCURRENTLY` (partial, live phone sessions by business), **no lock timeout**; waits for every older transaction to finish. An interrupted build leaves an invalid index; the migration refuses to continue and says `DROP INDEX CONCURRENTLY IF EXISTS …; then rerun` |
| Functions | 11, `CREATE OR REPLACE`, `plpgsql`, no dynamic SQL, `search_path` not set (they run with the caller's path; all names `public.`-qualified) |
| Triggers | 14, created in one transaction under the 5 s lock timeout; `CREATE TRIGGER` takes `SHARE ROW EXCLUSIVE` on each table, so the whole batch waits for, and then briefly blocks, writes on `users`, `businesses`, `api_sessions`, `verification_challenges` and the switch |
| Reason list | `revoked_reason_check` dropped and re-added in one transaction under the lock timeout |
| Existing data | No `UPDATE` of existing rows, no backfill: every generation comes from the column default (1). Existing Bearer sessions read as `transport = bearer`; existing challenges keep their columns. P3 must be 0 or the challenge `CHECK` fails to validate |
| `disable_ddl_transaction!` | Needed for `CONCURRENTLY`; each step is idempotent, so a partial run is completed by a plain rerun (proved above) |
| Prepared statements | Running web processes may log one `cached plan must not change result type` per process after the columns appear (§7); they retry |
| Roles | Needs a role that can `CREATE TRIGGER` and own the new tables: today the single runtime role (superuser, owner). Under R26 option B it must run as `wp_migrator`; the guarded-table ownership check of `PhoneSignInDatabaseGuards` then passes |
| PostgreSQL version | 16 in Production compose and CI; the rehearsal used 16.14. ≥ 11 is required (fast defaults) |
| Sessions and OTP | Phone sign-in stays off (switch row disabled, no override, no provider). Email OTP, Google, password and Bearer sessions keep working; the only change they see is the trigger cost per write |

### 13.3 Lock and downtime risk

No rewrite and no long exclusive lock. The risks are **waits**:

1. `ADD COLUMN`, the reason swap and `CREATE TRIGGER` need short exclusive or share-row-exclusive locks. Behind a long
   transaction they wait up to 5 s **and block new queries on that table while waiting**, then fail cleanly. A rerun is
   safe.
2. `VALIDATE` and `CREATE INDEX CONCURRENTLY` have no lock timeout. They do not block traffic, but `bin/migrate` can hang
   behind an old transaction (P2) until it ends.
3. With P2 clean, the expected total is well under a second of DDL on Production-sized tables (§12, §13.1); no
   maintenance window beyond the deploy itself is needed, but one is recommended for the first run (D-5: no rollback
   below the compatibility release afterwards).

### 13.4 Rollback limits

- **State A** (nothing written by the new code, no phone edit since `up`): `down` restores the previous catalog.
- After **any** phone edit, switch change or phone session: `down` is refused by design; roll forward or restore from
  backup (§8, states B–D).
- Never roll the **code** back below the compatibility release `08a1318e` (D-5).
- The event tables are append-only: once they hold rows, removing them destroys evidence and needs its own approval.

### 13.5 Preflight checklist (operator; read-only; NOT RUN)

| # | Check | Expected |
|---|---|---|
| F1 | `SELECT max(version) FROM schema_migrations` and `bin/rails db:migrate:status` in the **target image** | the compatibility release's migrations applied; the only pending migration is `20261221100000` |
| F2 | §6 P1 sizes | recorded; size the window |
| F3 | §6 P2 long transactions | none |
| F4 | §6 P3 | 0 |
| F5 | §6 P4 `server_version` | ≥ 11 (16 expected) |
| F6 | §6 P5 existing triggers | none on the five tables |
| F7 | Verified backup (`docs/rollback_strategy.md`) | restore tested |
| F8 | V1–V6 (`phone_otp_sign_in.md` §8.5.1) | done before the compatibility release (D-3) |
| F9 | Role: `SELECT rolsuper FROM pg_roles WHERE rolname = current_user` | recorded (R26) |

### 13.6 Deployment sequence (each step needs its own owner approval)

| Step | Action | Commit |
|---|---|---|
| 0 | V1–V6 recorded | — |
| 1 | Deploy the **compatibility release**; run its own pending migrations through `bin/migrate` (the database was at `20261203100000` on 2026-12-17, unverified since) | `08a1318e` |
| 2 | F1–F9; then `bin/migrate` from an image of `372ddb84` (migration only) or `main`: the pending list must be exactly `20261221100000` | `372ddb84` |
| 3 | V-after queries (§6) | — |
| 4 | Deploy `main` web and jobs with the switch **off** (`PendingMigrationGuard` refuses to boot while any migration is pending) | `c403091f` or later |
| 5 | Enabling: separate decision, blocked by R26 in code (`PhoneSignInDatabaseGuards`) and by §15.3 | — |

### 13.7 Owner approval checkpoint

**Not approved; not run.** Before step 2 the owner must approve, explicitly and separately: running M-P1 on
Development; running it on Production in the window chosen from F2; the preflight results F1–F9. This review approves
nothing.

## 14. M-P2 — unbound phone sign-in codes (owner decision 2026-12-22) [written; rehearsed on a disposable database only; NOT RUN anywhere shared]

### 14.1 Why

§2.12 of the [specification](phone_otp_sign_in.md) sends a real code to every deliverable number. When no eligible
account holds the number at start, the challenge is **unbound**: no subject, no business, no generations. M-P1's CHECK
`verification_challenges_phone_sign_in_generations` requires all three generations on every real phone `sign_in`
challenge, so it refuses an unbound one. M-P1 is unchanged (it is merged; editing a merged migration could leave a
database that ran the old text behind). M-P2 replaces that one CHECK under the same name.

### 14.2 Generated SQL (`db/migrate/20261222100000_allow_unbound_phone_sign_in_challenges.rb`)

```sql
SET lock_timeout = '5s';
BEGIN;
ALTER TABLE public.verification_challenges DROP CONSTRAINT IF EXISTS verification_challenges_phone_sign_in_generations;
ALTER TABLE public.verification_challenges ADD CONSTRAINT verification_challenges_phone_sign_in_generations CHECK (
  CASE WHEN purpose = 'sign_in' AND channel IN ('sms','whatsapp') AND NOT decoy
    THEN num_nonnulls(feature_generation, business_generation, user_generation) = 3
      OR (num_nonnulls(feature_generation, business_generation, user_generation) = 0
          AND subject_id IS NULL AND subject_type IS NULL AND business_id IS NULL)
    ELSE num_nonnulls(feature_generation, business_generation, user_generation) = 0
  END) NOT VALID;
COMMIT;
ALTER TABLE public.verification_challenges VALIDATE CONSTRAINT verification_challenges_phone_sign_in_generations;
RESET lock_timeout;
```

### 14.3 Locks, rewrite and data compatibility

| Statement | Lock on `verification_challenges` | Scan / rewrite |
|---|---|---|
| DROP + ADD … NOT VALID (one transaction) | ACCESS EXCLUSIVE, catalog only, `lock_timeout` 5 s | none |
| VALIDATE | SHARE UPDATE EXCLUSIVE (reads and writes continue) | one sequential read; no rewrite |

- **Strictly looser.** Every row valid under M-P1 stays valid, so VALIDATE cannot fail on existing data.
- No column, index, function, trigger or data change.
- `db/schema.rb` holds the new definition, and its version is `2026_12_22_100000`.
- The binding-immutability trigger (M-P1) is unchanged. An unbound challenge can never gain a binding later.

### 14.4 Rehearsal (2026-12-22, throw-away PostgreSQL 16.14, cluster `phone-otp-throwaway-rehearsal`, port 5499)

`work_pulse_3asb_e2e` on that cluster was dropped, recreated and loaded with the M-P1 schema, then:

- `up` took 6–7 ms and the constraint was validated.
- **Accepted:** an unbound real phone challenge.
- **Refused by the CHECK:** one generation only; a subject without generations; a business without generations; a decoy with generations; an email challenge with generations.
- A bound row with three generations passed the CHECK. It was stopped only by the foreign key, because the probe used no real user.
- `down` with an unbound row was refused (`IrreversibleMigration`) and left M-P2 in place.
- `down` without one restored M-P1's CHECK, validated.
- `up` twice is idempotent.

Specs:
- `spec/db/phone_otp_unbound_challenges_migration_spec.rb` (2 examples);
- `spec/db/phone_otp_sessions_migration_spec.rb`, which now checks that M-P1 followed by M-P2 is exactly `db/schema.rb`, and that M-P1 alone still builds its own CHECK.

### 14.5 Rollback limits

- `down` takes ACCESS EXCLUSIVE, counts unbound real phone sign-in challenges, and refuses while any exist.
- Unbound challenges end within the 30-minute challenge lifetime and are then removed by the retention job. So a rollback is possible after the feature has been off for longer than that, once the retention job has run.
- Rolling back M-P2 means rolling back the code of §2.12 first. Code written for §2.12 cannot run on M-P1's CHECK: every unbound start would fail with a CHECK violation (500).

### 14.6 Order and approval checkpoint

- M-P2 runs in the same `bin/migrate` step as M-P1, after it (version order). §13.6 step 2 then expects exactly `20261221100000, 20261222100000` pending.
- `PendingMigrationGuard` refuses to boot `main` while either is pending.
- **Not approved; not run** on Development, shared E2E, Staging or Production. Running it needs the same explicit approval as M-P1 (§13.7), recorded separately.

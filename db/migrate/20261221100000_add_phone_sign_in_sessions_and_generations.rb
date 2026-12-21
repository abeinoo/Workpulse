# M-P1 — phone one-time-code sign-in on the API: generations, bindings, switch
# and database guards (docs/architecture/phone_otp_migration_proposal.md;
# rules: phone_otp_sign_in.md §8.6.3, §8.6.4). Owner-approved schema, D-1…D-5.
#
# After this migration phone sign-in is still OFF: the switch row starts
# disabled, and no code creates a phone session.
#
# What it adds:
#   * three counters ("generations") that only go up: the global switch, each
#     business and each user. A phone challenge and a phone API session store the
#     three values they were created with and are valid only while all are
#     unchanged, so nothing issued before a disable can ever work again;
#   * triggers that advance a counter, revoke the live phone sessions and write
#     one append-only event, in the same statement as the change that causes it,
#     whoever makes that change (application, console, raw SQL);
#   * CHECKs that bind transport, sign-in method and generations together.
#
# Steps, each committed on its own (no DDL transaction), under LOCK_TIMEOUT
# wherever a lock could queue behind a long transaction:
#   1. new tables; 2. columns (constant defaults, no rewrite); 3. CHECKs NOT
#   VALID; 4. the revoked-reason list, swapped in one transaction; 5. VALIDATE
#   (blocks neither reads nor writes); 6. the partial index CONCURRENTLY;
#   7. functions, then the triggers of each table in one transaction, so no table
#   ever has a counter that moves without its event; 8. the switch row.
#
# Existing data: no row is updated, deleted or backfilled. Existing sessions read
# transport 'bearer' and stay valid; users and businesses read generation 1.
#
# Re-runnable: finished steps are skipped (functions are replaced). A failed
# concurrent index build is refused; recover with DROP INDEX CONCURRENTLY IF
# EXISTS index_api_sessions_live_phone_by_business; then rerun.
#
# Rollback: `down` works only while nothing depends on the objects (no phone
# session or challenge, no event except the switch's "initialized"). The first
# phone edit of any employee ends that window. Afterwards: forward only — switch
# the feature off, or replace a function in a new migration. Never drop events,
# never lower a generation.
#
# Deploy only after the compatibility release runs everywhere (D-5).
class AddPhoneSignInSessionsAndGenerations < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  LOCK_TIMEOUT = "5s".freeze
  LIVE_PHONE_INDEX = "index_api_sessions_live_phone_by_business".freeze
  REASON_CHECK = "api_sessions_revoked_reason_check".freeze

  EXISTING_REASONS = %w[logout logout_all admin_revoked refresh_reuse password_changed deactivated deleted
                        session_limit replaced_by_login].freeze
  PHONE_REASONS = %w[contact_changed business_deactivated feature_disabled].freeze

  TABLES = {
    "phone_sign_in_switch" => [ <<~SQL ],
      CREATE TABLE public.phone_sign_in_switch (
        id smallint PRIMARY KEY CONSTRAINT phone_sign_in_switch_singleton CHECK (id = 1),
        enabled boolean NOT NULL DEFAULT false,
        generation bigint NOT NULL CONSTRAINT phone_sign_in_switch_generation_positive CHECK (generation >= 1),
        changed_at timestamp(6) NOT NULL
      )
    SQL
    "phone_sign_in_switch_events" => [ <<~SQL ],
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
      )
    SQL
    "phone_session_generation_events" => [ <<~SQL, <<~SQL ],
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
      )
    SQL
      CREATE INDEX index_phone_session_generation_events_on_business_and_created
        ON public.phone_session_generation_events (business_id, created_at)
    SQL
    "user_phone_session_generation_events" => [ <<~SQL, <<~SQL ]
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
      )
    SQL
      CREATE INDEX index_user_phone_session_generation_events_on_user_and_created
        ON public.user_phone_session_generation_events (user_id, created_at)
    SQL
  }.freeze

  # [ table, column, definition ]; constant defaults are catalog-only.
  COLUMNS = [
    [ "api_sessions", "sign_in_method", "character varying" ],
    [ "api_sessions", "transport", "character varying DEFAULT 'bearer' NOT NULL" ],
    [ "api_sessions", "feature_generation", "bigint" ],
    [ "api_sessions", "business_generation", "bigint" ],
    [ "api_sessions", "user_generation", "bigint" ],
    [ "verification_challenges", "feature_generation", "bigint" ],
    [ "verification_challenges", "business_generation", "bigint" ],
    [ "verification_challenges", "user_generation", "bigint" ],
    [ "businesses", "phone_session_generation", "bigint DEFAULT 1 NOT NULL" ],
    [ "users", "phone_session_generation", "bigint DEFAULT 1 NOT NULL" ]
  ].freeze

  # Written NULL-safe: a CHECK passes when its expression is NULL.
  CHECKS = {
    "api_sessions_sign_in_method_check" => [ "api_sessions", <<~SQL.squish ],
      sign_in_method IS NULL OR sign_in_method = 'phone_otp'
    SQL
    "api_sessions_transport_check" => [ "api_sessions", <<~SQL.squish ],
      transport IN ('bearer','cookie')
    SQL
    "api_sessions_cookie_is_phone_only" => [ "api_sessions", <<~SQL.squish ],
      transport = 'bearer' OR sign_in_method IS NOT DISTINCT FROM 'phone_otp'
    SQL
    "api_sessions_phone_generations_present" => [ "api_sessions", <<~SQL.squish ],
      sign_in_method IS DISTINCT FROM 'phone_otp' OR (feature_generation IS NOT NULL AND business_generation IS NOT NULL AND user_generation IS NOT NULL)
    SQL
    "api_sessions_non_phone_generations_absent" => [ "api_sessions", <<~SQL.squish ],
      sign_in_method IS NOT DISTINCT FROM 'phone_otp' OR (feature_generation IS NULL AND business_generation IS NULL AND user_generation IS NULL)
    SQL
    "api_sessions_generations_positive" => [ "api_sessions", <<~SQL.squish ],
      COALESCE(feature_generation, 1) >= 1 AND COALESCE(business_generation, 1) >= 1 AND COALESCE(user_generation, 1) >= 1
    SQL
    "verification_challenges_phone_sign_in_generations" => [ "verification_challenges", <<~SQL.squish ],
      num_nonnulls(feature_generation, business_generation, user_generation) = CASE WHEN purpose = 'sign_in' AND channel IN ('sms','whatsapp') AND NOT decoy THEN 3 ELSE 0 END
    SQL
    "verification_challenges_generations_positive" => [ "verification_challenges", <<~SQL.squish ],
      COALESCE(feature_generation, 1) >= 1 AND COALESCE(business_generation, 1) >= 1 AND COALESCE(user_generation, 1) >= 1
    SQL
    "businesses_phone_session_generation_positive" => [ "businesses", <<~SQL.squish ],
      phone_session_generation >= 1
    SQL
    "users_phone_session_generation_positive" => [ "users", <<~SQL.squish ]
      phone_session_generation >= 1
    SQL
  }.freeze

  FUNCTIONS = {
    "phone_sign_in_override" => <<~'SQL',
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
      $$
    SQL
    "phone_session_business_cause" => <<~'SQL',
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
      $$
    SQL
    "phone_session_user_cause" => <<~'SQL',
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
      $$
    SQL
    "phone_session_event_insert_guard" => <<~'SQL',
      -- Event rows may only be written by the record triggers (nested trigger depth ≥ 2).
      CREATE OR REPLACE FUNCTION public.phone_session_event_insert_guard()
        RETURNS trigger LANGUAGE plpgsql AS $$
      BEGIN
        IF pg_trigger_depth() < 2 THEN
          RAISE EXCEPTION '% rows are written only by the database', TG_TABLE_NAME USING ERRCODE = 'restrict_violation';
        END IF;
        RETURN NEW;
      END;
      $$
    SQL
    "phone_sign_in_switch_before" => <<~'SQL',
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
      $$
    SQL
    "phone_sign_in_switch_after" => <<~'SQL',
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
      $$
    SQL
    "businesses_phone_session_before" => <<~'SQL',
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
      $$
    SQL
    "businesses_phone_session_after" => <<~'SQL',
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
      $$
    SQL
    "users_phone_session_before" => <<~'SQL',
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
      $$
    SQL
    "users_phone_session_after" => <<~'SQL',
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
      $$
    SQL
    "phone_session_binding_immutable" => <<~'SQL'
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
      $$
    SQL
  }.freeze

  # One transaction per table, in this order. The zz_ prefix keeps the phone
  # triggers last among the triggers of their table (alphabetical firing order).
  TRIGGERS = {
    "phone_sign_in_switch_events" => {
      "phone_sign_in_switch_events_append_only" =>
        "BEFORE UPDATE OR DELETE ON public.phone_sign_in_switch_events FOR EACH ROW EXECUTE FUNCTION public.audit_append_only_guard()",
      "phone_sign_in_switch_events_insert_guard" =>
        "BEFORE INSERT ON public.phone_sign_in_switch_events FOR EACH ROW EXECUTE FUNCTION public.phone_session_event_insert_guard()"
    },
    "phone_session_generation_events" => {
      "phone_session_generation_events_append_only" =>
        "BEFORE UPDATE OR DELETE ON public.phone_session_generation_events FOR EACH ROW EXECUTE FUNCTION public.audit_append_only_guard()",
      "phone_session_generation_events_insert_guard" =>
        "BEFORE INSERT ON public.phone_session_generation_events FOR EACH ROW EXECUTE FUNCTION public.phone_session_event_insert_guard()"
    },
    "user_phone_session_generation_events" => {
      "user_phone_session_generation_events_append_only" =>
        "BEFORE UPDATE OR DELETE ON public.user_phone_session_generation_events FOR EACH ROW EXECUTE FUNCTION public.audit_append_only_guard()",
      "user_phone_session_generation_events_insert_guard" =>
        "BEFORE INSERT ON public.user_phone_session_generation_events FOR EACH ROW EXECUTE FUNCTION public.phone_session_event_insert_guard()"
    },
    "phone_sign_in_switch" => {
      "zz_phone_sign_in_switch_before" =>
        "BEFORE INSERT OR UPDATE OR DELETE ON public.phone_sign_in_switch FOR EACH ROW EXECUTE FUNCTION public.phone_sign_in_switch_before()",
      "zz_phone_sign_in_switch_after" =>
        "AFTER INSERT OR UPDATE ON public.phone_sign_in_switch FOR EACH ROW EXECUTE FUNCTION public.phone_sign_in_switch_after()"
    },
    "api_sessions" => {
      "zz_api_sessions_phone_binding_immutable" =>
        "BEFORE UPDATE ON public.api_sessions FOR EACH ROW EXECUTE FUNCTION public.phone_session_binding_immutable()"
    },
    "verification_challenges" => {
      "zz_verification_challenges_phone_binding_immutable" =>
        "BEFORE UPDATE ON public.verification_challenges FOR EACH ROW EXECUTE FUNCTION public.phone_session_binding_immutable()"
    },
    "businesses" => {
      "zz_businesses_phone_session_before" =>
        "BEFORE INSERT OR UPDATE ON public.businesses FOR EACH ROW EXECUTE FUNCTION public.businesses_phone_session_before()",
      "zz_businesses_phone_session_after" =>
        "AFTER UPDATE ON public.businesses FOR EACH ROW WHEN (NEW.phone_session_generation <> OLD.phone_session_generation) EXECUTE FUNCTION public.businesses_phone_session_after()"
    },
    "users" => {
      "zz_users_phone_session_before" =>
        "BEFORE INSERT OR UPDATE ON public.users FOR EACH ROW EXECUTE FUNCTION public.users_phone_session_before()",
      "zz_users_phone_session_after" =>
        "AFTER UPDATE ON public.users FOR EACH ROW WHEN (NEW.phone_session_generation <> OLD.phone_session_generation) EXECUTE FUNCTION public.users_phone_session_after()"
    }
  }.freeze

  def up
    with_lock_timeout do
      TABLES.each { |name, statements| transaction { statements.each { |sql| execute(sql) } } unless table_exists?(name) }
      COLUMNS.each do |table, column, definition|
        execute("ALTER TABLE public.#{table} ADD COLUMN #{column} #{definition}") unless column_exists?(table, column)
      end
      CHECKS.each { |name, (table, expression)| add_check_not_valid(table, name, expression) unless constraint_exists?(table, name) }
      extend_revoked_reasons
    end

    CHECKS.each { |name, (table, _)| validate_check(table, name) }
    validate_check("api_sessions", REASON_CHECK)
    build_live_phone_index

    FUNCTIONS.each_value { |sql| execute(sql) }
    with_lock_timeout { TRIGGERS.each { |table, triggers| create_triggers(table, triggers) } }
    initialize_switch
  end

  def down
    with_lock_timeout do
      transaction do
        # Before the check: a row written between the check and the drop would be lost.
        execute("LOCK TABLE public.users, public.businesses, public.api_sessions, public.verification_challenges, " \
                "public.phone_sign_in_switch, public.phone_sign_in_switch_events, " \
                "public.phone_session_generation_events, public.user_phone_session_generation_events " \
                "IN ACCESS EXCLUSIVE MODE")
        refuse_down_with_history!

        TRIGGERS.each { |table, triggers| triggers.each_key { |name| execute("DROP TRIGGER #{name} ON public.#{table}") } }
        execute("DROP INDEX public.#{LIVE_PHONE_INDEX}")
        CHECKS.each { |name, (table, _)| execute("ALTER TABLE public.#{table} DROP CONSTRAINT #{name}") }
        execute("ALTER TABLE public.api_sessions DROP CONSTRAINT #{REASON_CHECK}")
        add_check_not_valid("api_sessions", REASON_CHECK, reason_expression(EXISTING_REASONS))
        validate_check("api_sessions", REASON_CHECK)
        COLUMNS.reverse_each { |table, column, _| execute("ALTER TABLE public.#{table} DROP COLUMN #{column}") }
        TABLES.keys.reverse_each { |name| execute("DROP TABLE public.#{name}") }
        FUNCTIONS.keys.reverse_each { |name| execute("DROP FUNCTION public.#{name}") }
      end
    end
  end

  private

  def extend_revoked_reasons
    return if select_value(<<~SQL.squish)
      SELECT 1 FROM pg_constraint
       WHERE conrelid = 'public.api_sessions'::regclass AND conname = '#{REASON_CHECK}'
         AND pg_get_constraintdef(oid) LIKE '%feature_disabled%'
    SQL

    transaction do
      execute("ALTER TABLE public.api_sessions DROP CONSTRAINT #{REASON_CHECK}")
      add_check_not_valid("api_sessions", REASON_CHECK, reason_expression(EXISTING_REASONS + PHONE_REASONS))
    end
  end

  def reason_expression(reasons)
    "revoked_reason IS NULL OR revoked_reason IN (#{reasons.map { |reason| connection.quote(reason) }.join(', ')})"
  end

  def add_check_not_valid(table, name, expression)
    execute("ALTER TABLE public.#{table} ADD CONSTRAINT #{name} CHECK (#{expression}) NOT VALID")
  end

  def validate_check(table, name)
    execute("ALTER TABLE public.#{table} VALIDATE CONSTRAINT #{name}")
  end

  def build_live_phone_index
    unless index_name_exists?(:api_sessions, LIVE_PHONE_INDEX)
      # Inside a transaction (migration spec only) CONCURRENTLY is not possible.
      concurrently = "CONCURRENTLY " unless connection.transaction_open?
      execute(<<~SQL)
        CREATE INDEX #{concurrently}#{LIVE_PHONE_INDEX}
          ON public.api_sessions (business_id, id) WHERE sign_in_method = 'phone_otp' AND revoked_at IS NULL
      SQL
    end

    valid = select_value("SELECT indisvalid FROM pg_index WHERE indexrelid = 'public.#{LIVE_PHONE_INDEX}'::regclass")
    return if [ true, "t" ].include?(valid)

    raise "index #{LIVE_PHONE_INDEX} is INVALID (a failed concurrent build): " \
          "DROP INDEX CONCURRENTLY IF EXISTS #{LIVE_PHONE_INDEX}; then rerun"
  end

  def create_triggers(table, triggers)
    missing = triggers.reject { |name, _| trigger_exists?(table, name) }
    return if missing.empty?

    transaction { missing.each { |name, definition| execute("CREATE TRIGGER #{name} #{definition}") } }
  end

  # The triggers set generation and changed_at and write the "initialized" event.
  def initialize_switch
    transaction do
      execute("SET LOCAL workpulse.operator = 'migration M-P1'")
      execute("SET LOCAL workpulse.change_reason = 'initial state: phone sign-in disabled'")
      execute("INSERT INTO public.phone_sign_in_switch (id, enabled) VALUES (1, false) ON CONFLICT (id) DO NOTHING")
    end
  end

  def refuse_down_with_history!
    used = select_value(<<~SQL.squish)
      SELECT EXISTS (SELECT 1 FROM public.api_sessions WHERE sign_in_method IS NOT NULL)
          OR EXISTS (SELECT 1 FROM public.verification_challenges
                      WHERE purpose = 'sign_in' AND channel IN ('sms', 'whatsapp'))
          OR EXISTS (SELECT 1 FROM public.phone_session_generation_events)
          OR EXISTS (SELECT 1 FROM public.user_phone_session_generation_events)
          OR EXISTS (SELECT 1 FROM public.phone_sign_in_switch_events WHERE change <> 'initialized')
          OR EXISTS (SELECT 1 FROM public.phone_sign_in_switch WHERE enabled)
    SQL
    return unless [ true, "t" ].include?(used)

    raise ActiveRecord::IrreversibleMigration,
          "phone sign-in data or events exist: this migration is forward-only now. Switch the feature off instead " \
          "(docs/architecture/phone_otp_migration_proposal.md §8)"
  end

  def constraint_exists?(table, name)
    select_value("SELECT 1 FROM pg_constraint WHERE conrelid = 'public.#{table}'::regclass AND conname = #{connection.quote(name)}").present?
  end

  def trigger_exists?(table, name)
    select_value("SELECT 1 FROM pg_trigger WHERE tgrelid = 'public.#{table}'::regclass AND tgname = #{connection.quote(name)}").present?
  end

  def with_lock_timeout
    execute("SET lock_timeout = '#{LOCK_TIMEOUT}'")
    yield
  ensure
    execute("RESET lock_timeout")
  end
end

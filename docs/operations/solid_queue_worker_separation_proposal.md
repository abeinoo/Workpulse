# Proposal: Solid Queue workers outside the Puma web container

**Status:** PROPOSAL, 2026-12-22. Nothing is changed in Production, `docker-compose.yml` or
`config/deploy.yml` by this document. Every step below needs separate owner approval.
**Context:** phone sign-in timing, `docs/architecture/phone_otp_sign_in.md` §15.3.2 (the
delivery-job channel).

## 1. Today

| Item | Value (docker-compose.yml / config/deploy.yml) |
|---|---|
| Web | one `web` container: Puma, `WEB_CONCURRENCY=2` processes × `RAILS_MAX_THREADS=5` threads |
| Jobs | `SOLID_QUEUE_IN_PUMA=true` → Puma's `solid_queue` plugin starts the supervisor; on Linux it runs in `:fork` mode (config/puma.rb), so the dispatcher and the `JOB_CONCURRENCY=2` worker processes (3 threads each, config/queue.yml) are **separate OS processes in the same container** |
| CPU / memory | no `cpus` / `mem_limit` on `web`; web and job processes share the host's cores and memory |
| Queue database | the production database (`queue:` connection, `SOLID_QUEUE_DB_POOL`) |

Production therefore does **not** run delivery jobs inside a request thread or in the web
process's GVL. That is what the test environment's in-process `:async` adapter does (§15.3
runs at 1 thread). What production shares is the CPU of one host.

## 2. Why separate

1. **Timing (phone sign-in).**
   - A real start enqueues `Verification::DeliverCodeJob`, which a worker then runs. A decoy job returns at once.
   - Whatever CPU the real delivery uses competes with the requests that follow.
   - A separate container with its own CPU allocation (`cpus` / `cpuset`) removes that competition. Separate processes on the same cores only reduce it.
   - Measured (specification §15.3.2, 1 thread, disposable cluster): with jobs in the web process the request after a real start is about 9 ms slower in median than after a decoy; with jobs in a separate worker process on the same machine the gap is gone (20.24 vs 20.42 ms), and §15.3 passes. The tail widens by about 3 ms at p90 from the worker's database polling.
   - Since the §2.12 flow every deliverable number gets a real code, so in-process jobs reveal deliverability, not accounts. Separation is therefore defence in depth for phone sign-in, not a condition the timing results depend on.
2. **Operations.**
   - A job that misbehaves (memory, CPU) no longer takes the web container down with it. See the October 2026 OOM incident.
   - Restarting workers (needed after `config/recurring.yml` changes) no longer restarts Puma.

## 3. Proposed change (not applied)

`docker-compose.yml`:

```yaml
  web:
    environment:
      SOLID_QUEUE_IN_PUMA: "false"     # was "true"
    # cpuset: "0-1"                    # optional, see §5

  jobs:
    build: { context: ., dockerfile: Dockerfile }   # same image as web
    restart: unless-stopped
    logging: *bounded-logging
    command: ["./bin/jobs"]
    depends_on:
      db: { condition: service_healthy }
    environment:                       # the same block as web (anchor it, e.g. &app-env)
      JOB_CONCURRENCY: ${JOB_CONCURRENCY:-2}
      SOLID_QUEUE_DB_POOL: ${SOLID_QUEUE_DB_POOL:-5}
    # cpuset: "2-3"                    # optional, see §5
    # no ports: the worker serves no HTTP
```

`config/deploy.yml` (Kamal):

```yaml
servers:
  web:
    - 135.181.46.35
  job:
    hosts: [ 135.181.46.35 ]
    cmd: bin/jobs
env:
  clear:
    SOLID_QUEUE_IN_PUMA: "false"
```

No application code changes. `config/solid_queue_in_puma.rb` already treats anything but
`"true"` as off.

## 4. Deployment sequence (each step needs approval)

1. Check the host has room for one more Rails process group: today's web RSS, plus about 300–500 MB for the worker (measure it, don't assume).
2. Check that no job is running or due within the next minutes (`solid_queue_claimed_executions` empty; recurring schedule in `config/recurring.yml`).
3. Deploy with `jobs` started first, then `web` with `SOLID_QUEUE_IN_PUMA=false`. Briefly two supervisors run, which Solid Queue allows (claims are row-locked; recurring tasks are deduplicated per run time).
4. Verify:
   - `solid_queue_processes` shows the `jobs` container's supervisor, dispatcher and workers, and no process from `web`;
   - one delivery or mailer job completes;
   - `sweep_pending_audit_events` runs on schedule (CLAUDE.md, `docs/durable_audit_operations.md`).
5. Watch memory and job latency for one business day.

**Rollback:** set `SOLID_QUEUE_IN_PUMA=true` on `web`, restart `web`, then stop `jobs`. No data
or schema change is involved. Queued jobs stay in the queue tables and are taken by the
in-Puma supervisor.

## 5. Risks and open decisions

| # | Decision for the owner |
|---|---|
| W1 | Separate container, yes or no. |
| W2 | CPU pinning (`cpuset`) or a CPU quota for `jobs`. Without it, contention on shared cores remains, though smaller. |
| W3 | Memory: host capacity for an extra Rails boot (OOM history). |
| W4 | Whether phone sign-in may be offered before W1 is applied. Phone stays OFF everywhere until the §15.3 decision. |

Other risks:
- Forgetting to restart `jobs` after a `recurring.yml` change. Add it to the deploy checklist.
- Two `.env` consumers: the worker needs the same encryption keys and messaging credentials as `web`, or deliveries fail.

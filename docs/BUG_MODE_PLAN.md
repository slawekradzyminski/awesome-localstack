# Bug mode: design and implementation plan

Status: **plan only, nothing implemented.** Implementation starts after the owner approves this
document (see [Open questions](#11-open-questions-for-the-owner)).

## 1. Goal and constraints

A manual-testing course wants the local stack to start with intentionally planted bugs, so
students can practise test techniques on a realistic shop with defects the trainer knows about.

- **One switch, two modes.** The stack runs either *without bugs* (the default, as today) or
  *with bugs* (every planted bug at once). No per-bug selection, presets or random sets
  (owner, 2026-12-03).
- **Every service of the local stack.** About 50 bugs over the backend, the frontend, the
  delivery micro-frontend and the warehouse, payment, notification, delivery and LLM services.
  Many show up in the order flow rather than on a single screen.
- **Local Docker only.** Production (awesome.byst.re, aitesters.byst.re) and the compatibility
  stack that gates the l20 course suite never run with bugs.
- **Bugs stay hidden.** They are in the code (all repositories are public), but not in this
  plan and not in the wiki's navigation or search. The trainer's answer key is a wiki page that
  is reachable only by its URL, which the owner hands to trainers. Agents with repository access
  can still find it; that is accepted.
- **Visible mode.** The frontend shows a "Training mode" badge and every service logs one
  `WARN` line at start-up, so nobody has to investigate which mode a stack is in.
- **The existing course bugs are not part of bug mode.** The ai-testers-api bugs (l15–l20 bug
  reports) and the behaviour the l20 suite asserts stay always on and never move behind the flag.
- **Quality policy unchanged.** With bug mode off the product behaves exactly as now; every
  reproducible defect outside bug mode and the course bugs is still fixed.

## 2. Switch and configuration

| Variable         | Values                                     | Default | Read by                                  |
|------------------|--------------------------------------------|---------|------------------------------------------|
| `APP_BUG_MODE`   | `true`/`false` (also `on/off/yes/no/1/0`)  | `false` | every app service and the frontend       |
| `APP_DEPLOYMENT` | `production` or unset                      | unset   | every app service and the frontend (guard) |

`APP_BUG_MODE` is the switch. `APP_DEPLOYMENT=production` is a new, explicit production marker
(section 3). Each Rust service parses `APP_BUG_MODE` with the boolean parser it already has, so
an unparsable value stops start-up with that service's usual configuration error.

How it reaches each component:

| Component | Where the switch is read | Start-up `WARN` |
|-----------|--------------------------|-----------------|
| backend-rs | `src/config/mod.rs` `Config::from_properties`, default in `src/config/profiles.rs` `BASE` | `src/main.rs` after `check_startup` |
| warehouse-service-rs | `src/config.rs` `Config::from_vars` (`env.boolean`) | `src/main.rs` `serve()` after `logging::init` |
| payment-service-rs | `src/config.rs` `Config::from_map` | `src/main.rs` `run()` after the "Starting" log |
| notification-service-rs | `src/config.rs` `Config::load` | `src/main.rs` after `logging::init` |
| delivery-service-rs | `src/config.rs` `Config::from_map` (`env.bool`) | `src/main.rs` `run()` next to the token warning |
| llm-service-rs | `src/config/mod.rs` `from_properties` | `src/main.rs` after `logging::init` |
| frontend | `/config.js`, written by the nginx entrypoint (section 6) | badge in the header |
| delivery micro-frontend | one line prepended to `remote.js` by delivery-service (section 6) | none (the host shows the badge) |

The `WARN` text is the same everywhere: `Bug mode is ON: planted defects are active (training only)`.

## 3. Production guard

Three independent layers. Any one of them is enough to keep bugs out of production.

### 3a. A production marker, and services that refuse to start

Not every service can tell production by its profile: warehouse, payment and notification run
with `docker` both locally and in production (locally with `docker,demo`), and delivery-service
has no profile at all. So production gets an explicit marker: `APP_DEPLOYMENT: production` on
every app service in `docker-compose.server.yml` (backend, warehouse, payment, notification,
llm, delivery and frontend, for awesome and aitesters), set through one YAML anchor.

Every service refuses to start when `APP_BUG_MODE` is on and `APP_DEPLOYMENT=production`. The
backend and llm-service also refuse with the `server` or `aitesters` profile, reusing the
`SHARED_PROFILES` check that already guards `password-reset.expose-token-in-response`; that also
covers the compatibility stack (`local,server`). Backend example in `Config::check_startup`:

```rust
if self.bug_mode {
    let shared: Vec<&str> = SHARED_PROFILES.into_iter().filter(|p| self.has_profile(p)).collect();
    if self.production_deployment || !shared.is_empty() {
        return Err(ConfigError(
            "APP_BUG_MODE must be off in production: it plants defects for training".into(),
        ));
    }
}
```

Refusing to start, rather than ignoring the switch, is deliberate: a misconfigured production
deploy fails its health check at once instead of running quietly with a dangerous flag. The
frontend entrypoint does the same (exits non-zero). Production secrets come from Ansible-written
env files (`.env.runtime`, `.env.payment`, …) that no static check can read on the server; this
layer covers them.

### 3b. Contract script: `scripts/verify-bug-mode-local-only.sh`

Modelled on `scripts/verify-rag-local-only.sh` and the static half of
`scripts/verify-db-access.sh`; runs without Docker. It fails when:

1. `APP_BUG_MODE` or `docker-compose.bugs.yml` appears where production is defined:
   `docker-compose.server.yml`, `ansible/` (env file templates and vars included), `nginx/`.
2. It appears in `docker-compose.compatibility.yml` (the l20 gate tests the real product).
3. It appears in `docker-compose.yml` or `lightweight-docker-compose.yml` (bug mode comes only
   with the opt-in overlay).
4. An app service in `docker-compose.server.yml` lacks `APP_DEPLOYMENT: production`
   (the script reads `docker compose config --format json`, as `verify-db-access.sh` does).
5. The overlay is missing, sets anything other than `APP_BUG_MODE`, publishes a port, overrides
   an image, or touches a service that is not an app service.

CI: one step in `.github/workflows/test.yml` after `Verify the docs RAG service stays local only`.

### 3c. Frontend host check

The frontend also ignores bug mode when `location.hostname` ends with `byst.re`. Cheap, and it
protects against a stray `config.js` even if both layers above failed.

## 4. The `bugs` module (all Rust services)

Each Rust service gets the same small module, `src/bugs.rs`:

```rust
/// Planted defects for manual-testing training. Off unless APP_BUG_MODE (docs/BUG_MODE_PLAN.md).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Bug { /* one variant per planted bug of this service, neutral names: B01, B02, … */ }

static MODE: OnceLock<bool> = OnceLock::new();

pub fn init(on: bool) { let _ = MODE.set(on); }

/// Whether `bug` is planted. All bugs share the one switch; the argument labels the injection
/// point so `grep 'bugs::on(Bug::'` lists every one.
#[must_use]
pub fn on(_bug: Bug) -> bool {
    #[cfg(test)]
    if let Some(mode) = TEST_MODE.with(Cell::get) { return mode; }
    MODE.get().copied().unwrap_or(false)
}

#[cfg(test)]
thread_local! { static TEST_MODE: Cell<Option<bool>> = const { Cell::new(None) }; }

/// Runs `f` with bug mode forced on or off on this thread (each test has its own thread).
#[cfg(test)]
pub fn with_mode<T>(on: bool, f: impl FnOnce() -> T) -> T { /* set, run, reset */ }
```

Why a process-wide flag rather than a value threaded through the application state: most
injection points are small pure functions (`tier_for`, `classify`, `is_expired`, `courier_step`)
that do not see the state. The flag keeps their signatures and keeps each bug to one `if`.

Every injection point has the same shape, so a reviewer can check that the correct branch is
the untouched original:

```rust
if crate::bugs::on(Bug::B07) { /* planted behaviour */ return …; }
// original code below, unchanged
```

Where the code is SQL text (a sort order, a filter, an offset), the `if` chooses between the
original string and the planted one; the original string stays byte-for-byte the same.

Code comments name the bug by ID only. What it does and how to find it lives in the answer key.

### Testing

- **Unit tests per bug** in the module of the injection point: one test with
  `bugs::with_mode(true, ..)` asserting the planted symptom. The existing tests (mode unset, so
  off) keep asserting correct behaviour. A planted bug that stops reproducing, or that leaks into
  off mode, fails `cargo test`.
- **One integration test binary per service**, `tests/bug_mode.rs` (its own process, so the
  global flag is safe), for bugs that live in SQL or HTTP handling, started the way the existing
  integration tests start the service, with `APP_BUG_MODE=true`.
- **Guard tests** per service: bug mode with `APP_DEPLOYMENT=production` (and, for backend and
  llm, with `server`, `aitesters`, `local,server`) is refused; local profiles start.
- **The e2e reference suite** (`awesome-localstack-e2e-tests`) and the l20 gate keep running with
  bug mode off and need no change. Their passing is the proof that off mode is untouched.

## 5. Frontend (`vite-react-frontend`)

Today every flag is a build-time `VITE_*` (`src/lib/runtimeConfig.ts`, baked by the
`Dockerfile`). Bug mode must not need a second build, so it becomes the first runtime setting.

- `public/config.js` (shipped default): `window.__APP_CONFIG__ = {};`. Without a default, the SPA
  fallback would answer `/config.js` with `index.html`, which the gateway's `nosniff` blocks.
- `deploy/docker-entrypoint.d/40-app-config.sh`, run by the official nginx image before nginx
  starts:

  ```sh
  #!/bin/sh
  set -eu
  on=$(printf %s "${APP_BUG_MODE:-}" | tr '[:upper:]' '[:lower:]')
  case "$on" in true|on|yes|1) on=1 ;; *) on= ;; esac
  if [ -n "$on" ] && [ "${APP_DEPLOYMENT:-}" = production ]; then
    echo "APP_BUG_MODE must be off in production" >&2; exit 1
  fi
  if [ -n "$on" ]; then mode='"training"'; else mode=null; fi
  printf 'window.__APP_CONFIG__ = { mode: %s };\n' "$mode" > /usr/share/nginx/html/config.js
  ```

- `index.html`: a classic `<script src="/config.js"></script>` (no `type="module"`) before the
  module script, so the value exists before the bundle runs. There is no CSP to update, and
  `src/test/indexHtml.test.ts` only checks the boot fallback.
- `deploy/nginx/default.conf`: `location = /config.js { add_header Cache-Control "no-cache" always; }`,
  like `/index.html`, so switching modes needs no hard reload.
- `src/lib/runtimeConfig.ts`: `isBugMode(config = window.__APP_CONFIG__, location = window.location)`
  returns `config?.mode === 'training'`, and `false` on `*.byst.re`.
- `src/lib/bugMode.ts`: `bugOn(id)`, the same one-switch-with-labels pattern as the Rust services.
- Badge: `src/components/layout/Navigation.tsx`, right after the brand link, outside the
  signed-in conditionals, so it also shows on the login page.

**What devtools reveal:** `window.__APP_CONFIG__` holds only `{ mode: "training" }`, which the
badge says anyway. There is no list of active bugs at runtime, because there is nothing to list.
The minified bundle does contain the planted branches; reading the source is out of bounds for
students, and the trainer says so.

**Testing:** Vitest per bug with `__APP_CONFIG__` stubbed to `{ mode: 'training' }`; the existing
tests run without it. The frontend runs Stryker; every planted branch is covered in both modes,
so its mutants are killed like any other branch's. The frontend's Playwright suites run in off mode.

## 6. Delivery micro-frontend

delivery-service serves the tracking micro-frontend (`mfe/src/*.ts`, embedded from `mfe/dist`
by `src/mfe.rs`). With bug mode on, `src/mfe.rs` `serve` prepends one line to `remote.js` only:
`globalThis.__DELIVERY_BUG_MODE__ = true;`. `remote.js` is already sent with `no-cache`, and the
hashed chunks stay untouched. The micro-frontend checks it through its own tiny `bugOn`. The
React host needs no change.

## 7. Compose: one overlay

**`docker-compose.bugs.yml`**, the "stack with bugs". The base files stay the "stack without bugs".

```yaml
# Opt-in bug mode for manual-testing training (docs/BUG_MODE_PLAN.md). Local only: never part
# of docker-compose.server.yml, docker-compose.compatibility.yml, Ansible or the gateway
# (scripts/verify-bug-mode-local-only.sh).
#
#   docker compose -f lightweight-docker-compose.yml -f docker-compose.bugs.yml up -d
#   docker compose -f docker-compose.yml -f docker-compose.bugs.yml up -d
x-bug-mode: &bug-mode
  APP_BUG_MODE: "true"
services:
  backend:              { environment: *bug-mode }
  warehouse-service:    { environment: *bug-mode }
  payment-service:      { environment: *bug-mode }
  notification-service: { environment: *bug-mode }
  delivery-service:     { environment: *bug-mode }
  llm-service:          { environment: *bug-mode }
  frontend:             { environment: *bug-mode }
```

Why an overlay rather than `APP_BUG_MODE: ${APP_BUG_MODE:-false}` passthrough in the base files:

- It is literally "one stack with bugs, one without": base file versus base file plus overlay.
- A leftover `APP_BUG_MODE=true` in someone's `.env` cannot turn bugs on, because the base
  files never read the variable.
- The contract script can state a simple rule (the variable exists only in the overlay), the
  same rule already used for `docker-compose.rag.yml` and `docker-compose.chaos.yml`.
- It works with both local profiles without editing either.

Switching modes is `up -d` with or without the overlay; Compose recreates only the app services.
The databases are shared between modes, so data created in one mode is visible in the other.
Documentation for students: a short "Bug mode" section in `docs/STUDENT_GUIDE.md` and on the wiki's
"Running locally" page that says how to start it and that bugs are planted, never which ones.

## 8. Bug catalogue (summary only)

The catalogue has **52 bugs**. Each has a neutral ID, the technique it trains, one injection point
in a function read in the current code, an observable symptom, reproduction steps and the
expected behaviour. Bugs that would mask each other (two bugs on the same field or the same
amount) were dropped while choosing. The full catalogue is the trainer's answer key; it is not
in this document or the wiki navigation.

| Component | Bugs | MVP |
|-----------|-----:|----:|
| backend-rs | 16 | 8 |
| frontend | 11 | 5 |
| warehouse-service-rs | 7 | 4 |
| payment-service-rs | 6 | 3 |
| notification-service-rs | 4 | 0 |
| delivery-service-rs (incl. micro-frontend) | 5 | 0 |
| llm-service-rs | 3 | 0 |
| **Total** | **52** | **20** |

Techniques covered: boundary values (11), data consistency across the order flow (8), state
transitions (7), equivalence classes (7), sorting, filtering and pagination (6), rounding and
money (5), time and time zones (4), error handling (2), authorization (2). Validation is
exercised inside the boundary and equivalence bugs.
About three quarters are visible in the UI; the rest are found through the API, emails, webhooks
or the effects of the order flow (stock, refunds, deliveries).

### The answer key page

- Source: `docs-site/docs/<hidden-path>/index.md` (the path is in the repository, as accepted).
- In `mkdocs.yml`: listed under `not_in_nav`, so the strict build accepts a page outside the nav.
- Front matter `search: exclude: true` (Material), so it is not in the search index.
- A `noindex, nofollow` robots meta (front matter `robots`, rendered by `docs-site/overrides/main.html`),
  and `docs-site/hooks/hidden_pages.py` removes such pages from `sitemap.xml`.
- No page links to it. The owner gives the URL to trainers.

## 9. Phasing and effort

Estimates are for one developer who knows the repositories, including unit tests and review.

| Phase | Scope | Effort |
|-------|-------|--------|
| **0. Switch and guards** | `bugs.rs`, switch, production marker check and `WARN` in six Rust services; frontend `config.js`, `isBugMode`, badge; micro-frontend flag; `APP_DEPLOYMENT` in `docker-compose.server.yml`; overlay; contract script and CI step; hidden wiki page skeleton | 3 days |
| **1. MVP: 20 bugs** | the core shopping and order flow: backend, frontend, warehouse, payment (counts in section 8) | 4 days |
| **1. Release** | backend-rs, frontend, warehouse, payment through the release train; e2e suite and l20 gate with bugs off; one manual walkthrough of all 20 with the overlay | 1.5 days |
| **2. The other 32** | remaining backend, frontend, warehouse and payment bugs; notification, delivery (with micro-frontend) and llm bugs | 6 days |
| **2. Release** | the remaining images; full walkthrough; answer key complete | 1.5 days |

MVP: about **8.5 working days**. Everything: about **16 working days**.

Phase 0 ships first, in its own PRs per repository: planted code never exists in a service whose
production guard is not released yet.

Optional later: a CI job that starts the lightweight stack with the overlay and checks the `WARN`
lines and `/config.js`.

## 10. Rejected alternative: separate images built with a Cargo feature

A `bugs` Cargo feature, built as `backend-rs:x.y.z-bugs` and so on, would keep planted code out of
production binaries entirely. That is its real advantage. It loses on everything else:

- **Two images per service per release**, seven services: the release train, image pins,
  `verify-image-pins.py`, `verify-release-images.py`, multi-arch builds and caches all double.
- **Planted code rots.** Default CI builds compile without the feature, so a refactor breaks a
  bug branch unnoticed unless every repository runs a feature matrix.
- **The frontend and the micro-frontend have no equivalent** without second builds.
- **Switching modes means pulling other images**, instead of `up -d` with an overlay.
- **The guard is not simpler.** A wrong tag pinned in production is as easy a mistake as a stray
  variable; the runtime flag's start-up refusal catches it wherever the variable came from.

## 11. Open questions for the owner

1. **Hidden page path.** Is an unlisted wiki page on the production wiki (awesome.byst.re/docs)
   acceptable, or should the answer key be served only by the local docs container?
2. **MVP cut.** The MVP is the core shop and order flow (20 bugs). Should the first release
   include a notification or delivery bug, so every course module has something?
3. **Authorization.** Two bugs touch access rules (one with the backend still protecting the
   data). Keep them, or leave authorization out of a manual-testing course?

## 12. Side findings (real defects, to fix separately)

Found while reading code for the catalogue; per the quality policy they get fixed, not planted:

- delivery-service-rs `src/domain.rs` `steps_to_delivery`: after the last failed attempt the next
  step is RETURNING, but the page still shows an estimated delivery.
- vite-react-frontend `src/components/orders/OrderList.tsx`: a one-item order shows "1 items".
- vite-react-frontend `src/components/cart/AddToCartButton.tsx` is not used anywhere.

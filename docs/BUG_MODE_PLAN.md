# Bug mode: design and implementation plan

Status: **plan only, nothing implemented.** Implementation starts after the owner approves this
document (see [Open questions](#10-open-questions-for-the-owner)).

## 1. Goal and constraints

A manual-testing course wants the stack to start with intentionally planted bugs, so students
can practise test techniques on a realistic shop with defects that a trainer knows about.

Constraints that shape the design:

- **One switch, two modes.** The stack runs either *without bugs* (the default, as today) or
  *with bugs* (all planted bugs at once). There is no per-bug selection, no presets and no
  random sets. This was the owner's call (2026-12-03): simpler to run, explain and support.
- **Production never runs with bugs.** Not awesome.byst.re, not aitesters.byst.re, not the
  compatibility stack that gates the l20 course suite.
- **The existing course bugs are not part of bug mode.** The ai-testers-api bugs (l15–l20 bug
  reports) and the behaviour the l20 suite asserts against production stay always on, exactly
  as today. Bug mode never touches them and they never move behind the flag.
- **Quality policy is unchanged.** With bug mode off the product must behave exactly as now;
  every reproducible defect outside bug mode and the course bugs is still fixed.
- **Safety net.** There is no mutation testing in the Rust services; the net is the contract
  scripts in `scripts/`, CI's Compose profile runs and the e2e reference suite
  (`awesome-localstack-e2e-tests`). Bug mode adds a contract script and unit tests per bug.

## 2. Switch and configuration

### Env contract

| Variable        | Values                                   | Default | Read by                      |
|-----------------|------------------------------------------|---------|------------------------------|
| `APP_BUG_MODE`  | `true`/`false` (also `on/off/yes/no/1/0`) | `false` | backend-rs, frontend (nginx) |

That is the whole contract. An empty or absent value means off. The backend parses it with the
existing `Properties::boolean`, so the accepted spellings match every other boolean setting; an
unparsable value stops start-up with the usual `APP_BUG_MODE=...: not a valid boolean` error.

### How it reaches each service

- **backend-rs:** a plain environment variable, set by the Compose overlay (section 6).
- **frontend:** the same variable on the frontend container; nginx writes it into `/config.js`
  at container start (section 5). No rebuild, the same image serves both modes.
- **Other Rust services** (warehouse, payment, notification, delivery, llm): not in scope for
  the MVP. If a later phase plants bugs there, each service gets the same variable and the same
  `bugs` module pattern.

### Visible indicator

With bug mode on, the frontend shows a small, permanent **"Training mode"** badge in the header
and the backend logs one `WARN` line at start-up (`Bug mode is ON: planted defects are active`).
Reasons: students and trainers always know which mode they are in, and bug reports from course
groups can be told apart from real defects (which the owner still wants fixed). The badge does
not say which bugs exist.

## 3. Production guard

Two independent layers, so one mistake is not enough to ship bugs to production.

### 3a. Backend refuses to start

`Config::check_startup` (`backend-rs/src/config/mod.rs`) gets one more check, next to the
existing `password-reset.expose-token-in-response` guard and reusing the same
`SHARED_PROFILES` list (`aitesters`, `server`):

```rust
if self.bug_mode {
    let shared: Vec<&str> = SHARED_PROFILES
        .into_iter()
        .filter(|profile| self.has_profile(profile))
        .collect();
    if !shared.is_empty() {
        return Err(ConfigError(format!(
            "APP_BUG_MODE must be off with the {} profile: it plants defects for training",
            shared.join(", ")
        )));
    }
}
```

This covers awesome.byst.re (`docker,server`), aitesters.byst.re (`aitesters`) and the
compatibility stack (`local,server`), whatever their env files contain. Production reads
secrets from `.env.runtime` written by Ansible, which no static check can see on the server;
this start-up refusal is what covers that file.

Tests in `src/config/mod.rs`: bug mode with `server`, with `aitesters`, with `local,server`
is refused with the exact message; bug mode with `local`, `docker` and `docker,demo` starts.

### 3b. Contract script: `scripts/verify-bug-mode-local-only.sh`

Modelled on `scripts/verify-rag-local-only.sh` and the static half of
`scripts/verify-db-access.sh`; runs without Docker. It fails when:

1. `APP_BUG_MODE` or `docker-compose.bugs.yml` appears anywhere production is defined:
   `docker-compose.server.yml`, `ansible/` (including the `.env.runtime` templates and vars),
   `nginx/` (both `app-gateway.conf` and `edge-gateway.conf`).
2. It appears in `docker-compose.compatibility.yml` (the l20 gate must test the real product).
3. It appears in the main local profiles `docker-compose.yml` or `lightweight-docker-compose.yml`
   (bug mode comes only with the opt-in overlay).
4. The overlay `docker-compose.bugs.yml` is missing, changes a service other than `backend` and
   `frontend`, sets anything other than `APP_BUG_MODE`, publishes a port or overrides an image.

CI: one step in `.github/workflows/test.yml`, right after
`Verify the docs RAG service stays local only`:

```yaml
- name: Verify bug mode stays out of production
  if: ${{ !cancelled() }}
  run: bash scripts/verify-bug-mode-local-only.sh
```

Optional third layer (recommended, cheap): the frontend ignores bug mode when
`location.hostname` ends with `byst.re`.

## 4. Backend (`backend-rs`)

### Configuration

- `src/config/profiles.rs`: add `("APP_BUG_MODE", "false")` to `BASE`, so the default is
  documented next to the other settings. No profile layer turns it on: there is deliberately
  no `bugs` profile, so `SPRING_PROFILES_ACTIVE` cannot switch it on by accident.
- `src/config/mod.rs`: `pub bug_mode: bool` on `Config`, read in `from_properties` with
  `p.boolean("APP_BUG_MODE", false)?`, plus the guard from section 3a.
- `src/main.rs`: after `check_startup`, call `bugs::init(config.bug_mode)` and log the `WARN`.

### `src/bugs.rs`

```rust
/// Planted defects for manual-testing training (docs/BUG_MODE_PLAN.md). Off unless APP_BUG_MODE.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Bug { Bm01, Bm02, Bm03, Bm04, Bm05, Bm06, Bm07, Bm12 }

static MODE: OnceLock<bool> = OnceLock::new();

pub fn init(on: bool) { let _ = MODE.set(on); }

/// Whether `bug` is planted in this process. All bugs share the one switch; the argument names
/// the injection point so every one can be found with `grep bugs::on(Bug::`.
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

Why a process-wide flag rather than a value threaded through `AppState`: most injection points
are small pure functions (`tier_for`, `classify`, `discount`, `can_move`) that do not see the
state. A `OnceLock` keeps their signatures unchanged and the diff per bug to one `if`. The
`Bug` argument is a label only: it keeps the answer key traceable to code, and it would allow
per-bug selection later without touching any injection point.

One injection point per bug, always in this shape, so a reviewer can verify the correct branch
is the untouched original:

```rust
if crate::bugs::on(Bug::Bm01) && lifetime_earned == 1_000 { return "BRONZE"; }
// original code below, unchanged
```

### Testing

- **Unit tests per bug**, in the module that holds the injection point: one test with
  `bugs::with_mode(true, ..)` that asserts the planted symptom, and the existing tests (mode
  unset = off) keep asserting the correct behaviour. A planted bug that stops reproducing, or
  leaks into off mode, fails `cargo test`.
- **One integration test binary** `tests/bug_mode.rs` (its own process, so the global flag is
  safe) for the bugs that need SQL: BM03 and BM04 (search). It starts the app with
  `APP_BUG_MODE=true` the same way the existing integration tests start it.
- **The e2e reference suite** (`awesome-localstack-e2e-tests`) and the l20 gate keep running
  with bug mode off; they need no change. Running them is the proof that off mode is untouched.
- **Guard tests** as in section 3a.

## 5. Frontend (`vite-react-frontend`)

Today every flag is build-time `VITE_*` (`src/lib/runtimeConfig.ts`, baked by the
`Dockerfile`). Bug mode must not need a second build, so it becomes the first **runtime**
setting.

### Runtime config written by nginx

- `public/config.js` (shipped default): `window.__APP_CONFIG__ = {};`
- `deploy/docker-entrypoint.d/40-app-config.sh`, copied into the image's
  `/docker-entrypoint.d/` (the official nginx image runs these scripts before nginx starts):

  ```sh
  #!/bin/sh
  set -eu
  case "$(printf %s "${APP_BUG_MODE:-}" | tr '[:upper:]' '[:lower:]')" in
    true|on|yes|1) mode='"training"' ;;
    *)             mode='null' ;;
  esac
  printf 'window.__APP_CONFIG__ = { mode: %s };\n' "$mode" > /usr/share/nginx/html/config.js
  ```

- `index.html`: `<script src="/config.js"></script>` before the module script, so the value is
  there before React mounts.
- `deploy/nginx/default.conf`: `location = /config.js { add_header Cache-Control "no-cache" always; }`,
  like `/index.html`, so switching modes needs no hard reload.
- `src/lib/runtimeConfig.ts`: `isBugMode(config = window.__APP_CONFIG__, location = window.location)`
  returns `config?.mode === 'training'` and `false` on `*.byst.re` (the optional third guard).
- `src/lib/bugMode.ts`: `bugOn(id: FrontendBug): boolean`, the same one-switch-with-labels pattern
  as the backend. The header shows the "Training mode" badge when it is on.

If the frontend container ever runs with a read-only root filesystem, the script writes to a
tmpfs path instead and nginx serves `/config.js` from there with `alias`; today it does not.

### What devtools reveal

`window.__APP_CONFIG__` holds only `{ mode: "training" }`: it says the stack is in bug mode
(which the badge says anyway) and nothing about which bugs exist. The bug IDs are neutral
(`BM08`), and there is no list of active bugs at runtime, because with one switch there is
nothing to list.

Honest limit: all three repositories are public, and the minified bundle contains the planted
branches. A determined student can find them by reading source. That is acceptable for a
black-box manual-testing course; the trainer should simply say that reading the source is out
of bounds. See open question 2 about where the answer key lives.

### Testing

Vitest per bug: render or call with `__APP_CONFIG__` stubbed to `{ mode: 'training' }` and
assert the symptom; the existing tests run with it absent and keep asserting correct behaviour.
The frontend does run Stryker; because every planted branch is covered in both modes, its
mutants are killed like any other branch. The frontend's own Playwright suites run in off mode.

## 6. Compose: overlay, not passthrough

**Recommendation: a `docker-compose.bugs.yml` overlay.**

```yaml
# Opt-in bug mode for manual-testing training (docs/BUG_MODE_PLAN.md). Local only: never part
# of docker-compose.server.yml, docker-compose.compatibility.yml, Ansible or the gateway
# (scripts/verify-bug-mode-local-only.sh).
#
#   docker compose -f lightweight-docker-compose.yml -f docker-compose.bugs.yml up -d
#   docker compose -f docker-compose.yml -f docker-compose.bugs.yml up -d
services:
  backend:
    environment:
      APP_BUG_MODE: "true"
  frontend:
    environment:
      APP_BUG_MODE: "true"
```

Why the overlay wins over `APP_BUG_MODE: ${APP_BUG_MODE:-false}` in `lightweight-docker-compose.yml`:

- It is "a profile with bugs and one without", which is what the owner asked for: the base file
  is the bug-free stack, the base file plus the overlay is the bugged one. Nothing else differs.
- A leftover `APP_BUG_MODE=true` in someone's `.env` cannot silently turn bugs on, because the
  base profiles never read the variable.
- The contract script can state a simple rule (the variable exists only in the overlay), the same
  rule already used for `docker-compose.rag.yml` and `docker-compose.chaos.yml`.
- It works with both local profiles (lightweight and full) without editing either.

Switching modes is `up -d` with or without the overlay; Compose recreates only `backend` and
`frontend`. The database is shared between modes, so data created in one is visible in the other.

Docs: a short "Bug mode" section in `docs/STUDENT_GUIDE.md` and the docs site, and the overlay
in `docs/PROFILE_URLS.md`. Optional: `make up-bugs` if the Makefile grows profile targets.

## 7. Bug catalogue

Every injection point below was read in the current code (backend-rs 1.2.1 `master`,
vite-react-frontend 3.16.0 `main`). IDs are neutral on purpose. None of them overlaps the
ai-testers-api course bugs or anything the l20 suite asserts.

| ID   | Technique trained              | Layer    | Injection point | Observable symptom |
|------|--------------------------------|----------|-----------------|--------------------|
| BM01 | Boundary values                | backend  | `src/cart/loyalty.rs` `tier_for` | A customer with exactly 1000 lifetime points is BRONZE, not SILVER (1001 is SILVER). |
| BM02 | Boundary values                | backend  | `src/catalog/inventory.rs` `classify` | Admin inventory: a product whose stock equals the low-stock threshold shows "In stock" instead of "Low stock". |
| BM03 | Boundary values, equivalence classes | backend | `src/catalog/search.rs` `filters` (`p.price <= max`) | Search with max price 25.00 hides a product priced exactly 25.00; min price still includes it. |
| BM04 | Pagination                     | backend  | `src/catalog/search.rs` `run` (`offset`) | Paging through search results skips one product at each page boundary; it is never shown on any page. |
| BM05 | Rounding                       | backend  | `src/cart/coupons.rs` `discount` | A percentage coupon rounds down: 15% off $33.33 gives $4.99, not $5.00. |
| BM06 | Time zones, boundary in time   | backend  | `src/cart/coupons.rs` `evaluate` (`valid_until`) | A coupon stops working one hour before its "valid until" time ("Coupon has expired"), as if an offset were applied twice. |
| BM07 | State transitions              | backend  | `src/orders/lifecycle.rs` `can_move` | An admin can move a DELIVERED order back to SHIPPED; every other backwards move is still refused. |
| BM08 | Boundary values                | frontend | `src/components/cart/CartItem.tsx` `maxQuantity` | The cart "+" button allows one more than the stock (stock + 1); saving it fails with an insufficient-stock error. |
| BM09 | Sorting                        | frontend | `src/components/products/ProductList.tsx` client sort `price-asc` | "Price: low to high" compares prices as text: $100.00 comes before $25.00. |
| BM10 | Time zones                     | frontend | `src/lib/reservation.ts` `parseInstant` | The checkout reservation countdown reads the UTC deadline as local time: in Poland (UTC+1 in winter) a fresh 30-minute hold shows as already expired; in a UTC browser it is correct. |
| BM11 | Error handling                 | frontend | `src/components/cart/CartItem.tsx` update `catch` | After a failed quantity update the error toast appears, but the row keeps showing the rejected quantity and the summary disagrees with the row until reload. Pairs with BM08. |
| BM12 | Rounding                       | backend  | `src/catalog/reviews.rs` `summary` (`divide_half_up`) | Average rating is truncated, not rounded: ratings 5, 5, 4 show 4.6 instead of 4.7. |
| BM13 | Validation (client vs server)  | frontend | `src/validators/auth.ts` `registerSchema.firstName` | The registration form accepts a three-letter first name; the backend rejects it after submit, so the error appears only on the server round trip. |
| BM14 | Rounding, equivalence classes  | frontend | `src/lib/money.ts` `convertFromUsd` | In a non-USD display currency amounts are floored, so some prices show one cent (or grosz) less than the backend's conversion; USD is unaffected. |

### Answer key (for the trainer)

For each bug: how to reproduce, the expected behaviour, and the planted change.

- **BM01.** Create a product priced exactly $1000.00, buy one (1 point per full unit), open
  *Loyalty*. Expected SILVER at `>= 1000`. Planted: `>= 1_000` behaves as `> 1_000`.
- **BM02.** Admin → Inventory, set a product's stock equal to the threshold (default threshold
  shown on the page). Expected "Low stock" (`quantity <= threshold`). Planted: `<`.
- **BM03.** Search with `maxPrice` equal to an existing product price. Expected the product
  listed (inclusive range, like `minPrice`). Planted: `p.price < max`. Good for showing
  asymmetric boundaries: the same value as `minPrice` works.
- **BM04.** Search with a small page size (or enough products for two pages) and compare page 1
  plus page 2 with the full list. Expected `offset = page * size`. Planted: `page * size + 1`
  for pages after the first.
- **BM05.** Admin creates a 15% coupon; cart subtotal $33.33 (e.g. 3 × $11.11); apply it.
  Expected $5.00 discount (HALF_UP of 4.9995). Planted: rounding down to cents.
- **BM06.** Admin creates a coupon valid until about 30 minutes from now; apply it. Expected
  accepted. Planted: `evaluate` compares `valid_until` with `now + 1h`.
- **BM07.** Admin → Orders, a DELIVERED order, change status to SHIPPED. Expected refused
  (DELIVERED is terminal). Planted: `can_move("DELIVERED", "SHIPPED")` returns true.
- **BM08.** Add a product with stock N to the cart, press "+" up to the limit. Expected the
  button disabled at N. Planted: the limit is N + 1.
- **BM09.** Catalogue, sort "Price: low to high" with prices of different digit counts (the seed
  has them). Expected numeric order. Planted: `String(a.price).localeCompare(String(b.price))`.
- **BM10.** Place an order (PENDING, 30-minute hold) in a browser on Europe/Warsaw time; open the
  order. Expected about 30:00 left. Planted: the `Z` suffix is no longer added, so the UTC
  `LocalDateTime` is parsed as local time. Change the OS time zone to UTC to show the difference.
- **BM11.** Trigger BM08 (or have another session lower the stock) and save the quantity.
  Expected the row to revert to the saved quantity with the error. Planted: the
  `setQuantity(safeItem.quantity)` reset in the error path is skipped.
- **BM12.** Three approved reviews with ratings 5, 5, 4 (needs a moderator). Expected 4.7
  (`divide_half_up`, one decimal). Planted: truncation.
- **BM13.** Register with first name "Ann". Expected the client message "First name must be at
  least 4 characters" before submit. Planted: client `min(3)`; the server still requires 4.
- **BM14.** Pick EUR (or PLN) as display currency, compare a few product prices with
  `GET /api/v1/currencies/convert`. Expected HALF_UP. Planted: `Math.floor` in `convertFromUsd`.

## 8. Phasing and effort

Estimates are for one developer who knows the repositories, including tests and review.

| Phase | Scope | Effort |
|-------|-------|--------|
| **0. Switch and guards** | backend `APP_BUG_MODE` + `bugs.rs` + start-up guard and tests; frontend `config.js` entrypoint, `isBugMode`, badge; `docker-compose.bugs.yml`; `scripts/verify-bug-mode-local-only.sh` + CI step; docs | 1.5 days |
| **1. MVP: 10 bugs** | BM01–BM05, BM07–BM11, each with its unit test(s); `tests/bug_mode.rs` for BM03/BM04 | 2.5 days |
| **1. Release** | backend-rs 1.3.0 and frontend 3.17.0 through the release train; e2e suite and l20 gate in off mode; one manual walkthrough of all 10 bugs with the overlay on Linux and macOS | 1 day |
| **2. More bugs** | BM06, BM12, BM13, BM14; trainer guide page in the docs site | 1.5 days |
| **2. Optional** | a CI job that starts the lightweight stack with the overlay and checks the backend start-up line and `/config.js`; bugs in other Rust services if the course asks | 1–2 days |

MVP total: about **5 working days**; phase 2: about **2.5–3.5 days**.

Order inside phase 1: the guards land first (phase 0) in their own PRs, so no planted code ever
exists without the production guard.

## 9. Rejected alternative: a separate image built with a Cargo feature

A `bugs` Cargo feature, built as `backend-rs:x.y.z-bugs` (and a second frontend build), would
keep planted code out of the production binary entirely. That is its real advantage. It loses
on everything else:

- **Two images per release.** The release train, image pins, `verify-image-pins.py`,
  `verify-release-images.py`, multi-arch builds and the CI caches would all double for backend
  and frontend.
- **Planted code rots.** Default CI builds compile without the feature, so a refactor can break
  a bug branch unnoticed unless CI runs a feature matrix (more build time on every PR).
- **The frontend has no equivalent.** It would need a second build with a `VITE_*` flag, i.e. a
  second image too.
- **Switching modes needs a pull of another image** instead of `up -d` with an overlay.
- **The guard is not simpler.** A wrong tag pinned in production is as easy a mistake as a stray
  variable, and the contract script has to check image tags instead of one variable, while the
  start-up guard of the runtime flag catches it no matter where the variable came from.

The runtime flag keeps one image, one test run and one release, and its two-layer guard makes
the residual risk (planted code present but dormant in production) acceptable.

## 10. Open questions for the owner

1. **Answer key location.** This plan (and therefore the public repository) contains the
   catalogue and answer key. Should the answer key move to private trainer material before the
   PR is merged, keeping only the IDs and techniques here?
2. **Badge.** Is a visible "Training mode" badge acceptable to the course, or should the
   indicator be the backend log line only?
3. **Hostname guard.** Add the frontend `*.byst.re` check (third layer), or rely on the backend
   guard and the contract script?
4. **Catalogue.** Approve, cut or swap bugs; in particular BM06 and BM10 depend on the browser
   time zone and need trainer explanation.
5. **Other services.** Keep bug mode to backend and frontend, or plan bugs in warehouse /
   payment services later?

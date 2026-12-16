# Continuation

Personal journal reader for Christine Clay Moreau. Content lives in Google Drive — the app reads and renders it. No CMS, no admin interface.

## Key facts

- **Content source**: Google Drive folder (read-only, service account). Files are named by date. No content in the database.
- **Database**: production is one Azure Database for PostgreSQL server (`continuation-db` in `continuation-rg`) **shared by Fly production and Azure production**, so both sites show the same visitor count and the same generated comments, and none of it is lost on deploy/restart. Staging has its own database (`continuation_staging`) and login on the same server. Development and test use SQLite. It stores only the visitor counter, cached AI-generated comments, and the recurring commenter roster (identity + memory). `DATABASE_URL` must be set in production — there is deliberately no SQLite fallback. Because two sites write to it, saves that can race (`generated_comments.file_id`, `commenters.username`) are backed by unique indexes and `CommentGeneratorService` updates the existing row on conflict instead of raising.
- **Deployment**: Fly.io (`ord` region) staging + production, and Azure Container Apps production. `main` is protected — changes land via PR — and deploys start only after CI passes on `main` (see CI / automation).
- **Ruby**: kept current automatically by the weekly dependency update (see CI / automation below) — check `.ruby-version` for the exact value rather than trusting a number in this doc. Local dev runs in Docker (`docker compose up`), so no local Ruby/rbenv install is required.
- **Rails cache is per-machine and temporary**: no `cache_store` is configured, so `Rails.cache` (`drive/*` keys) is Rails' default file store in the container's `tmp/cache`. Each site/machine has its own, and it starts empty after every deploy or restart (only the *database* is shared and persistent). Clear one manually if needed: `fly ssh console --command "/rails/bin/rails runner 'Rails.cache.delete(\"drive/files_by_year\")'"` (swap the key, or add `--app continuation-staging` for staging).

## Commands

Local dev runs entirely in Docker — no local Ruby/bundle install needed. `.env` and `config/master.key` are bind-mounted in at runtime, never baked into the image.

```bash
docker compose up                                # local dev server on http://localhost:3000
docker compose exec web bin/rails test           # test suite (excludes system tests)
docker compose exec web bin/rails test:system    # browser tests (Capybara + Cuprite/headless Chrome)
docker compose exec web bin/brakeman --no-pager  # static security analysis
docker compose exec web bin/bundler-audit        # CVE check
gh pr create --fill                              # main is protected: changes land via PR; merging deploys once CI passes
```

(`web` is a one-off container — if `docker compose up` isn't already running, use `docker compose run --rm web <cmd>` instead of `exec`.)

After a fresh clone, activate the git hooks:
```bash
git config core.hooksPath .githooks
```
This enables a pre-commit hook that auto-corrects rubocop offenses on staged files and blocks the commit if any can't be fixed automatically.

```bash
# Azure production logs — live tail (no workspace needed)
az containerapp logs show --name continuation --resource-group continuation-rg --follow

# Azure production logs — query last 50 lines from Log Analytics
az monitor log-analytics query \
  --workspace $(az monitor log-analytics workspace show \
    --resource-group continuation-rg --workspace-name continuation-logs \
    --query customerId -o tsv) \
  --analytics-query "ContainerAppConsoleLogs_CL | where ContainerAppName_s == 'continuation' | project TimeGenerated, Log_s | order by TimeGenerated desc | limit 50" \
  -o table
```

```bash
# Staging: https://continuation-staging.fly.dev
fly ssh console --app continuation-staging --command "/rails/bin/rails runner '...'"
fly logs --app continuation-staging

# Production: https://continuation.fly.dev
fly ssh console --command "/rails/bin/rails runner '...'"
fly logs
```

## Architecture

**Routes**: `/` → home (year list), `/:year` → entry list, `/:year/:slug` → entry

**GoogleDriveService** (`app/services/google_drive_service.rb`): all Drive access. The folder listing (`drive/files_by_year/v2`, which carries each doc's Drive `modifiedTime`) and the recordings list are cached for `REFRESH_INTERVAL` (5 min) — that's how long an edit or a new entry takes to show up. Entry HTML (`drive/file/:id/:modified_time`) and per-entry word counts (`drive/words/:id/:modified_time`) are keyed by `modifiedTime`, so a doc is re-exported only when it actually changed; the home page's total is summed from the per-entry counts. Since comments regenerate when the entry HTML's hash changes, an edit also gets fresh comments on that entry's next view after the refresh. Bump the `files_by_year` key version if `Entry`'s members change (cached Marshal'd structs with old members can't be loaded).

**CommentGeneratorService** (`app/services/comment_generator_service.rb`): generates era-appropriate fake blog comments + reply threads via Claude Haiku. Comments are stored in `generated_comments` table with a SHA-256 hash of the entry HTML. Stale hash → regenerate. Requires `ANTHROPIC_API_KEY`. Commenters are persistent identities backed by the `Commenter` model (`username`, `personality`, `memory_summary`) — the prompt is given the existing roster and asked to reuse it, updating each commenter's memory after every entry so opinions/relationships evolve across entries instead of resetting each time.

**Admin endpoints** (`app/controllers/admin/maintenance_controller.rb`, gated by `ADMIN_TOKEN` via the `X-Admin-Token` header): `POST /admin/clear_comments` deletes `generated_comments` only — commenter roster/memory persists, so regenerated comments keep continuity. `POST /admin/refresh_comments` (`app/services/comments_refresh_service.rb`) wipes both `generated_comments` and `Commenter` and rebuilds every entry's comments oldest-to-newest, so use it when the generation prompt itself changes and you want continuity rebuilt cleanly from scratch.

**Year theming**: `data-year` attribute on `<body>` drives CSS. 2008 = MySpace/emo, 2009 = cosmic/neon. Defined in `app/assets/stylesheets/application.css` and `app/helpers/year_theme_helper.rb`.

**Banner ads**: configured per-year in `config/banner_ads.yml`, rendered via `app/views/shared/_banner_ad.html.erb`.

**Voice recordings**: optional per-entry audio, looked up via `GoogleDriveService#audio_for(slug)` (cache key `drive/audio_by_slug/v2` — bump the version if `AudioFile`'s members change, since a cached struct with old members can't be loaded) and streamed through `GET /:year/:slug/audio` (`entries#audio`, `ActionController::Live` — never buffers the whole file in memory). Honors single `Range: bytes=` requests with a 206 (proxied to Drive as a ranged download) — Safari won't play or seek `<audio>` without that. Rendered via `app/views/shared/_audio_player.html.erb` + `audio_player_controller.js` (Stimulus; `disconnect()` pauses playback on Turbo navigation away from the entry). `list_files` filters to `mimeType = 'application/vnd.google-apps.document'` specifically so audio files sharing the same Drive folder aren't mistaken for journal entries — don't drop that filter. `scripts/voice-memo-sync/` (see README) automates getting recordings from macOS Voice Memos into the Drive folder.

## Environment variables

| Variable | Required | Purpose |
|---|---|---|
| `DATABASE_URL` | Yes (production) | Postgres URL. Fly: `fly secrets`. Azure: container app secret `database-url`, referenced by the env var |
| `GOOGLE_DRIVE_FOLDER_ID` | Yes | Drive folder containing journal files |
| `GOOGLE_SERVICE_ACCOUNT_JSON` | Yes | Service account JSON (single-line string) |
| `ANTHROPIC_API_KEY` | No | Enables AI comment generation |
| `ADMIN_TOKEN` | No | Enables `POST /admin/clear_comments` and `POST /admin/refresh_comments` |

## CI / automation

- **CI** runs on every PR and push: Brakeman, bundler-audit, importmap audit, RuboCop, tests, system tests (headless Chrome, preinstalled on the `ubuntu-latest` runner — see `.github/workflows/ci.yml`'s `system_test` job)
- **Merge to `main`** → CI runs on `main` → **only if it passes**, two independent deploy pipelines start in parallel:
  - **Fly.io** (`fly-deploy.yml`): staging deploy → smoke test `continuation-staging.fly.dev` → production deploy
  - **Azure** (`azure-deploy.yml`): build image → deploy to Container Apps → smoke test `christineclaymoreau.lol`
- **Deploys are gated on CI**: both deploy workflows trigger on `workflow_run` (CI completed), not `push`, and run only when `conclusion == 'success'` and the CI run was for a push. They check out and deploy `workflow_run.head_sha` — the exact commit CI tested — not whatever `main` points at by then. CI runs can finish out of order when commits land close together, so `bin/ci-is-latest-main` skips the deploy if `main` has already moved past the tested commit (the newer commit's own CI run deploys instead) — otherwise an older commit could deploy last and roll production back. Note `workflow_run` workflows always run from the copy on the default branch, so edits to them only take effect once merged.
- **Branch protection** (repository ruleset "Protect main", defined in `.github/rulesets/protect-main.json`): `main` can't be pushed to directly, force-pushed, or deleted; changes need a PR (no approval required — this is a solo repo), and the PR can't merge until CI's `scan_ruby`, `scan_js`, `lint`, `test`, and `system_test` checks pass. Bypass: **repository admins only, and only via a PR merge** (an admin can't push to `main` directly either) — an emergency escape hatch: `gh pr merge <n> --squash --admin` merges a PR with failing/pending checks (e.g. a hotfix while CI itself is broken). Use sparingly; the deploy still only happens if CI passes on `main` afterwards.
  - **The weekly dependency PR** (`automated/` branch) is opened with `GITHUB_TOKEN`, and GitHub doesn't start workflows for events created by that token — so CI's `pull_request` run never happens on it. `workflow_dispatch` is the exception, so the `update` job runs `gh workflow run ci.yml --ref <branch>` (CI has a `workflow_dispatch` trigger for this), and the `merge` job waits on `gh pr checks --required --watch` before merging. (GitHub Actions can't simply be a ruleset bypass actor: that's only allowed for organization-owned repos.) Its merge to `main` is also made with `GITHUB_TOKEN`, so it doesn't trigger CI on `main` or the deploy workflows — which is why that workflow deploys Fly production and Azure itself.
  - `dependabot-auto-merge.yml` only auto-merges `dependabot/` branches. It must not touch `automated/` ones: the weekly workflow merges those itself after verifying staging, and never merges a `needs-review` major bump — merging on CI alone would skip both. (Its manual `auto-merge-existing` job does include `automated/` PRs but skips any labeled `needs-review`.)
  - To change the rule: edit the JSON, then `gh api -X PUT repos/leclaist/continuation-azure/rulesets/$(gh api repos/leclaist/continuation-azure/rulesets --jq '.[] | select(.name=="Protect main") | .id') --input .github/rulesets/protect-main.json`. Renaming a CI job silently breaks merging (the old required check name never reports) — update the ruleset in the same PR.
- **Smoke tests** are all `bin/smoke <base-url> [attempts] [sleep]` (also runnable locally, e.g. `bin/smoke http://localhost:3000`): waits for `/`, then follows real links home → earliest year → its first entry with one cookie jar, checking actual content (year list, `data-year` theme, non-empty entry), and a `Range` request for the entry's recording if it has one. Change smoke behavior there, not in the workflows.
- **Nightly 08:00 UTC** (`.github/workflows/nightly-live-check.yml`, also `workflow_dispatch`): runs `bin/smoke` against all three sites, then `bin/rails live:check` (`lib/tasks/live.rake`) inside Fly production via `fly ssh console`, using production's own credentials and bypassing `Rails.cache`. It fails on: Drive auth/listing failure, an empty folder, a doc dated without a year (Date.parse would file it under the *current* year), two docs with the same date (second is unreachable), an empty export of the newest entry, a recording with no matching entry, a failed ranged fetch, or an invalid Anthropic key / retired `CommentGeneratorService::MODEL`, or an unreachable/unmigrated database. Undated docs (e.g. working notes) are only printed as a warning. Failure alerts via GitHub's failed-workflow notification.
- **Dependabot PRs** auto-merge when CI passes (the CI checks are required by the `main` ruleset anyway)
- **Weekly Monday 9am UTC**: `Update Ruby and dependencies` workflow updates Ruby + gems, then decides whether it's safe to ship automatically:
  - It diffs `Gemfile.lock` before/after `bundle update --all` to catch any gem crossing a major version boundary (a minor/patch-only update is always considered safe).
  - **No major bump** → normal path: CI → deploy staging → smoke test (`bin/smoke`, which reuses one session cookie across requests — see the `json` incident below for why) → deploy production → merge to `main` → deploy Azure.
  - **Major bump, and that gem isn't already an explicit `Gemfile` dependency** → auto-remediates: resets the lockfile, adds a `gem "<name>", "< <next major>"` pin, reruns `bundle update --all`. If that now resolves clean, it proceeds through the normal path above with a note in the PR about what got pinned and why.
  - **Major bump on a gem that's already explicit in the `Gemfile`, or remediation still doesn't resolve** → skips auto-merge and the production/Azure deploys (staging still deploys, for visibility), labels the PR `needs-review`, and assigns + requests review from the repo owner — that's the alert; it rides GitHub's own notifications rather than a separate channel.
  - Source: `.github/workflows/update-dependencies.yml`, jobs `update` (detection/remediation), `verify-staging`, `deploy-production`, `merge`, `deploy-azure`.
- **Incident (2026-09)**: an automated `bundle update --all` bumped `json` 2.x → 3.0, which made `JSON.parse` keyword-only. `ActiveSupport::JSON.decode` (used to decrypt an *existing* session cookie) still calls it positionally, so every request carrying a session cookie 500'd — a fresh, cookie-less request always worked, which is why it looked intermittent rather than broken. Fixed by pinning `gem "json", "< 3"`. This is the reason the smoke tests above reuse a cookie and `test/integration/session_persistence_test.rb` exists, and the reason the major-bump detection/remediation above was added.

### GitHub Actions secrets

| Secret | Used by |
|---|---|
| `FLY_API_TOKEN` | Production deploy |
| `FLY_STAGING_API_TOKEN` | Staging deploy (scoped to `continuation-staging`) |

## Testing

`docker compose exec web bin/rails test` runs the full suite (or `docker compose run --rm web bin/rails test` if the app isn't already up). Tests live in `test/` mirroring `app/` structure.

**When to add or update tests:**
- New controller action → add a test in `test/controllers/`
- New model method or validation → add a test in `test/models/`
- New helper method with logic → add a test in `test/helpers/`
- New or changed JS/Stimulus interaction (a click actually doing the right thing in a real browser) → add a test in `test/system/`
- Changed behaviour → update the corresponding test

**Patterns in use:**
- Controllers: stub `GoogleDriveService.new` (and `CommentGeneratorService.new` for entries) using the `stub` helper in `test_helper.rb`. Use `fake_entry` and `fake_drive_service` to build doubles.
- Visitor flows (`test/integration/visitor_flow_test.rb`): use `drive_service_with(entries)` + `drive_entry("2008-11-14")` instead — a real `GoogleDriveService` (via `allocate`, so no auth) with only the Drive API calls faked, so its real year grouping/sorting/slug lookup runs. `fake_drive_service#file_by_slug` returns its canned entry for *any* slug, so it can't catch a link/slug mismatch. The same file renders every year configured in `YearThemeHelper::THEMES`, `banner_ads.yml` and `music_playlists.yml` — adding a year there gets tested automatically.
- `CommentGeneratorService` caching/continuity: `run_comments_for` in its test stubs `Anthropic::Client.new` with a canned reply and returns `[comments, api_calls]`, so cache hits can assert zero API calls.
- Models: plain `ActiveSupport::TestCase` — transactional fixtures handle teardown automatically.
- Helpers: include the module directly in an `ActiveSupport::TestCase` subclass.
- `with_env` in `EntriesControllerTest` is the pattern for temporarily setting ENV vars in a test.
- Session/cookie round-trips: `test/integration/session_persistence_test.rb` makes two requests reusing the same session cookie, with forgery protection forced on via `setup`/`teardown` (`test.rb` disables it by default, which would otherwise skip the real encrypted-cookie decrypt path entirely). Use this pattern for anything touching session or cookie serialization.
- System tests (`test/system/`, `ApplicationSystemTestCase`): real headless-Chrome browser tests via Capybara + Cuprite, run serially (`parallelize(workers: 1)` — forking around a spawned browser subprocess is unreliable). Same `GoogleDriveService.stub(:new, svc)` pattern as controller tests works here too, since Capybara's Puma server runs in-process. Driver options (timeouts, `browser_path`, Chrome flags) must be passed through `driven_by :cuprite, options: { ... }` in `application_system_test_case.rb` — Rails' `driven_by` re-registers the Capybara driver itself on every test (ignoring any separate `Capybara.register_driver` call), so options set any other way are silently dropped. `fake_drive_service`'s `audio_bytes:` keyword exists so audio-player tests can serve real decodable bytes (a generated silent WAV) instead of an arbitrary string — the browser only actually fires `play`/`pause` events for audio it can decode. Not parallelizable with the rest of the suite but otherwise run the same way.

**After writing or editing any code or tests, always run:**
```bash
docker compose exec web bin/rubocop -A        # auto-correct style issues
docker compose exec web bin/rails test        # confirm nothing broke
docker compose exec web bin/rails test:system # if you touched test/system or JS controllers
```

**What's intentionally not tested:**
- `GoogleDriveService`'s Drive API calls (its pure name → date/slug logic *is* tested in `test/services/google_drive_service_test.rb`; the live API is covered by the nightly `live:check` instead)
- The actual LLM output of `CommentGeneratorService#generate` / `CommentsRefreshService#call` — real Anthropic API calls are expensive, non-deterministic, and slow, so none of these tests call it. `test/services/comment_generator_service_test.rb` instead stubs `Anthropic::Client.new` (same pattern as `GoogleDriveService.stub`) and asserts on the *prompt* the service builds — that it includes the entry's own content, the right year-specific voice, and the existing commenter roster. That proves the model is given the right thing to be relevant about; it can't prove the model's reply actually is relevant. Caching/staleness behavior (`stale?` hash comparison) is covered separately in `test/models/generated_comment_test.rb`.

## Skills

| Skill | What it does |
|---|---|
| `/update-deps` | Audit, update Ruby + gems locally, commit and push |
| `/clear-comments` | Delete cached comments so they regenerate on next visit; commenter identities/memory are kept |
| `/refresh-comments` | Wipe all comments *and* commenter memory, then regenerate every entry oldest-to-newest so continuity is rebuilt cleanly |
| `/add-environment` | Set up secrets for a new Fly.io environment from local credentials |
| `/azure-setup` | Set up or update Azure infrastructure and wire it into the GitHub Actions deploy pipeline |
| `/set-year-bg <year> <source>` | Set or replace the background image for a given year's theme (URL or local file path) |
| `/view-logs [n\|follow]` | Show last N Azure production log lines (default 50), or tail live with `follow` |

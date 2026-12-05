# BWI Deployment Controller

Promotes accepted releases of Basin Water Intelligence (BWI) to Vercel and watches production.

This repository contains no application source. The source is private. The controller reads one allow-listed,
pinned release tag from the private source repository `iwmi-deployments/bwi` and deploys exactly that tag.

**Targets:** production (always), staging (optional)\
**Vercel project:** `bip-iwmi`\
**Trigger:** manual only, plus a health check every 30 minutes\
**Organization:** IWMI

---

## Targets

| | Production | Staging (optional) |
| --- | --- | --- |
| Tags | plain `vX.Y.Z` only | `vX.Y.Z-rc.N` only |
| Allow-list | [`releases/production.json`](releases/production.json) | [`releases/staging.json`](releases/staging.json) |
| GitHub environment | `production` | `staging` |
| Vercel deployment | production (`pull --environment=production`, `build --prod`, `deploy --prebuilt --prod`) | preview (`pull --environment=preview`, `build`, `deploy --prebuilt`) |
| Route checks | `PRODUCTION_URL` (public) | the deployment's own URL, through deployment protection with the automation bypass header |
| On failed route checks | automatic rollback to the previous production deployment | the run fails, production is untouched |
| Concurrency group | `promote-production` | `promote-staging` |

Staging is optional. A project without it leaves out the `staging` environment and the `STAGING_ENABLED` variable.
The workflow then refuses a staging run in preflight with `staging-not-configured`, before the `staging`
environment is ever named, so GitHub never creates it. When staging is used, promote to production the same commit
that passed staging, tagged `vX.Y.Z`.

## Principles

- **Manual only.** Promotions start from `workflow_dispatch`, never from a push, pull request or schedule.
- **Allow-listed and pinned.** A tag deploys only if the target's allow-list lists it, and its tag object, commit
  and tree match exactly. The commit must also be on the source repository's `main`. Each target accepts only its
  own tag form.
- **Human approval.** The `promote` job runs in the protected `production` or `staging` environment and waits for a
  reviewer.
- **Fresh runs only.** A run must be a first attempt whose head commit is the current `main`. Re-runs are refused
  (`stale-run`), because they would replay an older workflow file and allow-list.
- **Public logs, no secrets.** This repository and its Actions logs are public. Steps print only
  `stage <name>: ok` or `stage <name>: FAIL (exit N)`, plus a small, fixed set of lines and failure codes. They never
  print secret values, source, tool output or response bodies.
- **Environment-scoped secrets.** Every secret lives in its environment, never at repository level. Each is passed
  only to the steps that need it, as an environment variable, never on a command line.

## How a promotion runs

The inputs are `release_tag`, e.g. `v1.0.0`, and `target` (`production` by default, or `staging`). Each run is
titled `Promote <target> <tag> by @<actor>`.

| # | Stage | What happens |
| --- | --- | --- |
| 1 | Preflight (no secrets, before approval) | `check-run.sh` confirms the dispatcher is the release promoter and the run is fresh and on current `main`. `check-target.sh` confirms the tag form suits the target and that staging is enabled. The tag must be in the target's allow-list. The target, tag, commit and tree go to the job summary for the reviewer. |
| 2 | Approval | A reviewer approves the `promote` job in the target's environment. |
| 3 | Re-check | `promote` repeats the run and target checks and never trusts preflight's outputs. It then confirms the environment holds every secret it needs, and for production a valid `PRODUCTION_URL`. |
| 4 | Fetch and verify | The tag is fetched over SSH with a read-only deploy key and verified against the allow-list. |
| 5 | Tools | The Vercel CLI is installed twice from this repository's lockfile (`tools/`). `check-native.sh` confirms each copy holds the lockfile's native binary, and the digest is recorded before any application code exists. |
| 6 | Application | `npm ci --ignore-scripts` and the Vercel configuration pull. For production, the deployment that `PRODUCTION_URL` serves now is recorded as the rollback target. Then the build (with no token), the tool re-check, and the deploy from the verified copy. |
| 7 | Identify | `deploy-identity.sh` fails closed unless the deploy produced exactly one `READY` deployment of the right kind: target and environment `production`, or a `preview` for staging. For production, `PRODUCTION_URL` must then serve that deployment (`alias-not-updated` otherwise). |
| 8 | Check | Production: `/` and `/api/health` on `PRODUCTION_URL` must return 200, and `/` must send the security headers (up to three attempts). Staging: `/` and `/api/health` on the deployment URL must return 200 with the bypass header. |
| 9 | Roll back (production, only when step 8 fails) | `vercel rollback` restores the recorded previous deployment and prints `rollback: ok` or `rollback: FAIL`. The job fails either way. |
| 10 | Record | The target, tag, commit, tree and deployment id go to the job summary. |

GitHub keeps at most one pending run per concurrency group, so a new dispatch replaces an older pending one for the
same target. Check the run queue before dispatching.

**After a rollback.** Vercel stops assigning production domains to new production deployments after a rollback,
until the rollback is undone. A later promotion then stops at `alias-not-updated` without touching the live site.
Fix the release, then undo the rollback (promote the intended deployment) in the Vercel dashboard before the next
promotion.

## Monitoring

[`health.yml`](.github/workflows/health.yml) runs every 30 minutes, and on demand. It has no secrets, only
`contents: read` and `issues: write`. It checks `PRODUCTION_URL` with [`health-check.sh`](scripts/health-check.sh):
`/` and `/api/health` must return 200, and `/` must send `X-Content-Type-Options: nosniff`, `X-Frame-Options`
(`DENY` or `SAMEORIGIN`), `Strict-Transport-Security` with a positive `max-age`, and a `Referrer-Policy`. It logs
status codes and header names only. It tries twice before failing.

On failure, [`incident.sh`](scripts/incident.sh) opens one issue labelled `incident`, or comments on the one already
open. When a later check passes, it closes the issue. GitHub disables scheduled workflows in a public repository
after 60 days without commits. Re-enable it from the Actions tab if that happens.

## Secrets and variables

Secrets, per environment:

| Secret | `production` | `staging` | Used for |
| --- | --- | --- | --- |
| `SOURCE_DEPLOY_KEY` | yes | yes | Read-only SSH access to the source tag |
| `VERCEL_TOKEN` | yes | yes | Pull, inspect, deploy and rollback. Short-lived, and scoped to the team. |
| `VERCEL_ORG_ID`, `VERCEL_PROJECT_ID` | yes | yes | The Vercel team and project. These are secrets so they are masked in the public log. |
| `VERCEL_AUTOMATION_BYPASS_SECRET` | no | yes | The `x-vercel-protection-bypass` header for staging route checks. It is written to a file under `umask 077` and passed to curl as `-H @file`, never on argv. |

Repository variables:

| Variable | Value |
| --- | --- |
| `RELEASE_PROMOTER` | The only GitHub user who may dispatch a promotion: `s19835` |
| `PRODUCTION_URL` | The public production origin, `https://` and host only, with no trailing slash, e.g. `https://<project>.vercel.app` |
| `STAGING_ENABLED` | `true` only when the `staging` environment is set up. Leave it unset otherwise. |

## Separation of duties

Today one person, `s19835`, is the release promoter, the code owner and the environment reviewer. Once someone else
is available, a second approver is strongly recommended:
- Add them as a required reviewer on the `production` environment, and turn on "Prevent self-review".
- Add them in [`CODEOWNERS`](.github/CODEOWNERS), which has a commented example line.
- Require two approvals on `main`, so an allow-list entry needs a second pair of eyes.

## Security notes

`vercel build` runs application and dependency code as the same user, before the deploy step uses the Vercel token.
The workflow guards against this:
- The build cannot pass anything to later steps; its `GITHUB_ENV`, `GITHUB_PATH`, `GITHUB_OUTPUT` and summary files
  are emptied.
- `Verify tools` fails with `tool-integrity` if a loader or preload variable is set, or if the tool digest changed.
- Deploy, the alias check and rollback run from a separate, pre-installed copy of the CLI with an empty global
  configuration.
- The rollback target is recorded before any application code runs.

**The native CLI binary.** Vercel CLI 68.4.0 is a launcher (`dist/vc.js`) that runs a native binary from the
platform package `@vercel/vc-native-linux-x64`. That package is an optional dependency pinned in the lockfile with a
sha512 integrity, and `npm ci --ignore-scripts` installs it, because it needs no install script. Only when the
package is missing does the launcher download the binary at run time (`dist/native-download.js`), from the npm
registry into `$XDG_CACHE_HOME/com.vercel.cli/native/`. That location is outside every digested directory.
`check-native.sh` refuses that case, so the binary that runs is always the one from the lockfile, and it is covered
by the tool digest.

**Accepted residual risk.** A process started during the build could keep running into the deploy step on the same
VM. Hosted runners also grant passwordless sudo. The in-job checks stop accidental or untargeted tampering, not a
targeted attacker. This is mitigated by a short-lived Vercel token. Removing it entirely would need a separate
deploy job fed by build artifacts, which a public repository rules out. The staging bypass secret is exposed to the
same risk, but it only reaches preview deployments.

## Setup checklist for a new project

1. **Source repository**, private, in the organisation. It needs CI on pull requests, protected `main`, and annotated
   release tags on `main`.
2. **Controller repository**, a copy of this one in the personal account. Update the source repository in
   `releases/*.json` and in the case 19 check of `tests/run.sh`, the Vercel project name in this README, and
   [`CODEOWNERS`](.github/CODEOWNERS). Run `gitleaks git` on it. Make it public only after steps 3 to 6, because
   protected environments with required reviewers need a public repository on the free plan.
3. **Deploy key.** Generate a new SSH key pair. Add the public half to the source repository as a read-only deploy
   key. This needs a source admin. Store the private half as `SOURCE_DEPLOY_KEY` in each environment.
4. **Environments.** Create `production` with a required reviewer and deployment branches limited to `main`. For
   staging, create `staging` the same way.
5. **Secrets** per environment, as in the table above. Use a Vercel token scoped to the project's team, with an
   expiry. Set each value with `gh secret set NAME --env <environment>` from stdin, never on argv.
6. **Variables:** `RELEASE_PROMOTER` and `PRODUCTION_URL`, plus `STAGING_ENABLED=true` when staging exists.
7. **Vercel project.** Disconnect its Git integration, so that no push deploys anything. Keep deployment protection
   on for preview URLs. For staging, create a "Protection Bypass for Automation" secret. Check that the project's
   Node.js version is one the pinned CLI supports. Make the first production deployment some other way, because a
   production promotion needs a live `PRODUCTION_URL` to record as its rollback target.
8. **Dry run.** Promote an `-rc` tag to staging, if there is one, then the matching plain tag to production.

## Backend readiness

The BWI app has no database or storage today. When it gains one, add a migration stage to the promote job before
**Install**, as the Manuscript Review Tracker controller does with Supabase. That stage uses a checksum-pinned CLI,
links, previews, then applies the migrations, and runs no application code. Its secrets must be env-scoped and its
steps quiet.
- Add the stage to staging first, and run every migration there before production.
- Before the first production migration, require automated backups and a restore test that has actually been run.
- Make migrations backward compatible with the previous release. A rollback restores the previous application but
  not the previous schema.

## Adding a release

Open a pull request that adds exactly one entry to the target's allow-list: a plain `vX.Y.Z` tag to
[`releases/production.json`](releases/production.json), or a `vX.Y.Z-rc.N` tag to
[`releases/staging.json`](releases/staging.json). Give the tag's `tag_object`, `commit` and `tree`. It is reviewed
under [`CODEOWNERS`](.github/CODEOWNERS). Only entries on `main` can be promoted. The tag must be annotated and point
at a commit on the source repository's `main`.

Read the three values from a clone of the source repository with the tag fetched:

```sh
git fetch origin tag v1.0.0
git rev-parse v1.0.0             # tag_object
git rev-parse 'v1.0.0^{commit}'  # commit
git rev-parse 'v1.0.0^{tree}'    # tree
```

The entry then looks like this:

```json
"v1.0.0": {
  "tag_object": "<40-hex tag object>",
  "commit": "<40-hex commit>",
  "tree": "<40-hex tree>"
}
```

## Handover

Use this when the person who owns the controller, the deploy key or the Vercel token leaves or hands the app over. BWI values are shown; for another app, substitute its repos and project.

Facts checked against the docs (2026-12-03):
- A GitHub repo transfer keeps webhooks, secrets and deploy keys ([GitHub docs](https://docs.github.com/en/repositories/creating-and-managing-repositories/transferring-a-repository)). The docs say nothing about **environments and their protection rules**, so verify them after the transfer and recreate them if they're missing.
- Vercel personal tokens belong to the account that created them, and stop working for the team when that account leaves. Replace them first and revoke them last.

### 1. Prepare the successor (before changing anything)
- The successor has their own GitHub account and is an **owner** of `iwmi-deployments` (org → People → Invite → Role: Owner), which gives admin on `bwi` and `iwmi-bwi-deploy`.
- The successor is a member of the Vercel team that owns the project (`bip-iwmi`), with a role that can deploy.
- The successor creates their own local secrets folder, a private folder outside any repo, using the layout in `env template.md`: names only, with their own values.

### 2. Repos stay in `iwmi-deployments`
- Default: nothing moves. The successor is already an org owner (step 1). Only approvers and credentials change below.
- Only if the repos must leave the organisation: transfer each one (`gh api -X POST repos/iwmi-deployments/<repo>/transfer -f new_owner=<org>`). The controller must stay **public**; on the free plan, environments only work there. If IWMI wants to own `iwmi-deployments` formally, an owner can switch the org to the Corporate Terms instead.
- After a transfer only, verify, and recreate anything missing (the steps in "Setup checklist for a new project" above):
  - environment `production` (and `staging`, if used) exists;
  - the required reviewer is now the **successor**, and the branch policy is `main` only;
  - the secrets are listed (`gh secret list --env production -R <new>/iwmi-bwi-deploy`);
  - the variables `RELEASE_PROMOTER=<successor>` and `PRODUCTION_URL` are set;
  - the `protect-main` ruleset is active and the Actions workflows are enabled.
- Update `.github/CODEOWNERS` to the successor, through a PR.
- After a transfer only: everyone updates their local clone with `git remote set-url origin https://github.com/<new>/iwmi-bwi-deploy.git`.

### 3. Hand over approvals
- Add the successor as an environment reviewer **before** removing yourself, so there is never a moment with no approver.
- Better: keep two reviewers from now on (the successor plus a second IWMI person), then raise the ruleset's required approvals to 1.

### 4. Replace the credentials that belong to the outgoing owner
- **Vercel token:**
  - The successor creates their own token, scoped to the Vercel team, with an expiry.
  - They set it as `VERCEL_TOKEN` in each controller environment.
  - Run one release or staging deploy to prove it works. **Only then** revoke the old token in Vercel.
  - If the team has a service account, prefer a token owned by that account, so the next handover doesn't need this step.
- **Deploy key** (it sits in the outgoing owner's secrets folder):
  - a. The successor generates a new pair: `ssh-keygen -t ed25519 -N "" -C "bwi-deploy-controller (read-only)" -f "<their secrets>/bwi-source-deploy-key"`.
  - b. An admin adds the new `.pub` half to `iwmi-deployments/bwi` → Settings → Deploy keys, with **write access unchecked**.
  - c. The successor sets the private half as `SOURCE_DEPLOY_KEY` in each controller environment: `gh secret set SOURCE_DEPLOY_KEY --env production -R <repo> < <key>`.
  - d. After a successful run, the admin deletes the old deploy key.
- **`VERCEL_ORG_ID` and `VERCEL_PROJECT_ID`:** leave them. They change only if the Vercel project moves to another team.
- **App runtime secrets** (for example `ADMIN_PASSWORD` and `ADMIN_JWT_SECRET`, if the admin panel is enabled): rotate them with `scripts/vercel-env-sync.sh` from the successor's secrets file, then redeploy.

### 5. Hand over the knowledge
- Share the secrets-folder layout as **names only**: `iwmi-bwi.env`, `bwi-source-deploy-key` and its `.pub`, and `env template.md`. Never send secret values; the successor creates their own.
- Point them to:
  - in the source repo: `docs/DEPLOYMENT.md`, `docs/DATA-POLICY.md`, `docs/ARCHITECTURE.md` and `scripts/preflight.sh`;
  - this README.
- Do **one test release together**: an `-rc` tag to staging if it's configured, otherwise a small production release. The successor runs preflight, tags, writes the allow-list PR, starts the run and approves it.

### 6. After the handover
- An owner removes the outgoing person from the `iwmi-deployments` organisation and the Vercel team. Do this **only after** steps 2–5 are verified.
- Confirm the `Production health` workflow still runs on schedule, and that the successor watches the controller repo so `incident` issues reach them.
- The outgoing person deletes their local BWI secrets folder, deploy key and controller clone.

### What breaks if you skip this
- The outgoing owner remains the only approver, so releases stall.
- Their Vercel token stops authorising once they leave the team, so deploys fail.
- The controller stays under a personal account that nobody else can administer.

## Layout

| Path | Contents |
| --- | --- |
| `.github/workflows/promote-production.yml` | The promotion workflow, for both targets |
| `.github/workflows/health.yml` | The production health check and incident issues |
| `.github/dependabot.yml` | Weekly updates for the pinned actions and `tools/` |
| `releases/` | The release allow-lists, one per target |
| `scripts/` | Run and target checks, source fetch, release verification, deploy and inspect identity, native binary check, tool digest, quiet stage runner, URL check, health check, incident issues, pinned SSH host keys |
| `tools/` | The lockfile for the pinned Vercel CLI |
| `tests/` | Offline tests for the scripts and workflows |

## Tests

```sh
bash tests/run.sh
```

This runs every script, and the workflows' own step bodies, against local fixtures and stub `vercel`, `curl` and
`gh` commands. It also checks the workflow structure: where secrets appear, the permissions, the target wiring and
the rollback condition. It touches neither GitHub nor live infrastructure. It needs `git`, `jq` and `ruby`.

## License

[MIT](LICENSE)

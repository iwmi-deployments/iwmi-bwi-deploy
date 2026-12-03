# BWI Deployment Controller

Promotes accepted releases of Basin Water Intelligence (BWI) to production.

This repository contains no application source. The source is private. The controller reads one allow-listed,
pinned release tag from the private source repository `iwmiwaplus/BWI` and deploys exactly that tag.

**Target:** production (Vercel project `bip-iwmi`)\
**Trigger:** manual only\
**Organization:** IWMI

---

## Principles

- **Manual only.** Runs start from `workflow_dispatch`, never from a push, pull request or schedule.
- **Allow-listed and pinned.** A tag deploys only if [`releases/production.json`](releases/production.json) lists
  it, and its tag object, commit and tree match exactly. The commit must also be on the source repository's `main`.
- **Human approval.** The `promote` job runs in the protected `production` environment and waits for a reviewer.
- **Fresh runs only.** A run must be a first attempt whose head commit is the current `main`. Re-runs are refused
  (`stale-run`), because they would replay an older workflow file and allow-list.
- **Public logs, no secrets.** This repository and its Actions logs are public. Steps print only
  `stage <name>: ok` or `stage <name>: FAIL (exit N)`, plus a small, fixed set of failure codes. They never print
  secret values, source, or tool output.
- **Environment-scoped secrets.** Every secret lives in `production`, never at repository level. Each is passed only
  to the step that needs it, as an environment variable, never on a command line.

## How a promotion runs

The only input is `release_tag`, e.g. `v1.0.0`. Each run is titled `Promote production <tag> by @<actor>`.

| # | Stage | What happens |
| --- | --- | --- |
| 1 | Preflight (no secrets, before approval) | `check-run.sh` confirms the dispatcher is the release promoter, the run is fresh and on current `main`, and the tag is listed. The tag, commit and tree go to the job summary for the reviewer. |
| 2 | Approval | A reviewer approves the `promote` job in `production`. |
| 3 | Re-check | `promote` repeats `check-run.sh` itself and never trusts preflight's outputs. |
| 4 | Fetch and verify | The tag is fetched over SSH with a read-only deploy key and verified against the allow-list. |
| 5 | Tools | The Vercel CLI is installed from this repository's own lockfile (`tools/`), and its digest is recorded before any application code exists. |
| 6 | Application | `npm ci --ignore-scripts`, Vercel configuration pull, build (with no token), tool re-check, then deploy. The build produces the Vite single-page app and the `api/index.ts` function that the source's `vercel.json` configures. |
| 7 | Identify and check | `deploy-identity.sh` fails closed unless the deploy produced exactly one `READY` production deployment. Then `/` and `/api/health` must return 200 on the deployment URL, and the tag, commit, tree and deployment id are recorded. |

The release promoter is the repository variable `RELEASE_PROMOTER` (`s19835`). Runs share the concurrency group
`promote-production`. GitHub keeps at most one pending run per group, so a new dispatch replaces an older pending
one. Check the run queue before dispatching.

## Secrets (`production` environment)

| Secret | Used for |
| --- | --- |
| `SOURCE_DEPLOY_KEY` | Read-only SSH access to the source tag |
| `VERCEL_TOKEN`, `VERCEL_ORG_ID`, `VERCEL_PROJECT_ID` | The application deploy. The IDs are secrets so they are masked in the public log. |

## Security notes

`vercel build` runs application and dependency code as the same user, before the deploy step uses the Vercel token.
The workflow guards against this:
- The build cannot pass anything to later steps; its `GITHUB_ENV`, `GITHUB_PATH`, `GITHUB_OUTPUT` and summary files
  are emptied.
- `Verify tools` fails with `tool-integrity` if a loader or preload variable is set, or if the tool digest changed.
- Deploy runs from a separate, pre-installed copy of the CLI with an empty global configuration.

**Accepted residual risk.** A process started during the build could keep running into the deploy step on the same
VM. Hosted runners also grant passwordless sudo. The in-job checks stop accidental or untargeted tampering, not a
targeted attacker. This is mitigated by a short-lived Vercel token. Removing it entirely would need a separate
deploy job fed by build artifacts, which a public repository rules out.

The route checks call the deployment's own `*.vercel.app` URL. If Vercel deployment protection covers that URL,
the checks fail with `routes: FAIL / 401` and nothing else changes; the deployment is already live by then.

## Adding a release

Open a pull request that adds exactly one entry to [`releases/production.json`](releases/production.json), with the
tag's `tag_object`, `commit` and `tree`. It is reviewed under [`CODEOWNERS`](.github/CODEOWNERS). Only entries on
`main` can be promoted. The tag must be annotated and point at a commit on the source repository's `main`.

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

## Layout

| Path | Contents |
| --- | --- |
| `.github/workflows/promote-production.yml` | The promotion workflow |
| `releases/` | The release allow-list |
| `scripts/` | Run checks, source fetch, release verification, deploy identity, tool digest, quiet stage runner, pinned SSH host keys |
| `tools/` | The lockfile for the pinned Vercel CLI |
| `tests/` | Offline tests for the scripts and the workflow |

## Tests

```sh
bash tests/run.sh
```

This runs the verification, fetch, run-check and log scripts against local fixtures, and checks that the workflow
uses its secrets only in step environments. It touches neither GitHub nor live infrastructure. It needs `git`,
`jq` and `ruby`.

## License

[MIT](LICENSE)

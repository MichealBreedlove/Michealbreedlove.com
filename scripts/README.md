# Weekly lab status check

The Windows task **Dashboard Data Refresh** runs on the collector every Monday at 9 a.m. local time by default. It refreshes node checks in the portfolio snapshot at `assets/cluster/dashboard-data.json`. The site marks snapshots older than 21 days as archived. The collector does not log into other machines or verify application health.

## Check without publishing

Run these commands from the portfolio repository root in Windows PowerShell 5.1 or PowerShell 7.

```powershell
# Offline tests with artificial inputs
.\scripts\tests\Test-DashboardRefresh.ps1
node .\scripts\tests\test-dashboard-status.cjs

# Collect and inspect the proposed snapshot in memory
$preview = .\scripts\Update-DashboardData.ps1 -NoShip | ConvertFrom-Json
$preview.nodes | Format-Table name, resolution, status
```

The preview reads the configured snapshot, checks names, sends pings when allowed and reads configured metrics. It does not change the checkout, start a transcript, invoke GitHub or write configuration.

## What the results mean

| Value | Evidence |
|---|---|
| Local | The check ran on the collector. |
| Configured DNS | The configured host returned one private IPv4 address. |
| Verified alias | An explicit local alias passed reverse and forward DNS verification. |
| Configured address | The configuration supplied a private IPv4 address directly. |
| Online | The machine was local or answered a ping. |
| Unresolved | No unique, acceptable target could be established. No ping was attempted. |
| No reply | The verified target was unreachable or did not answer two pings. |
| Probe unavailable | Permissions or another local fault prevented a reliable ping result. |

Only the collector and confirmed replies count toward `nodes_online`. The earlier collector used a single failure label for DNS, permission and ping failures. Old snapshots cannot distinguish among those causes.

## Private configuration

`Register-DashboardRefreshTask.ps1` registers the task and seeds `%USERPROFILE%\.dashboard-refresh\config.json` from `dashboard-refresh.config.sample.json` if absent. The local file stays outside Git. For a new installation, set `repo_path` to the clean local checkout, and replace the example entries in `nodes[].host`. The four public labels are fixed. Local configuration cannot replace their displayed names or roles.

The collector retries the configured host on every run. When a DNS lookup returns no address, `Probe-DashboardNode.ps1` reads the local SSH configuration as plain text. It accepts one explicit stanza for that public label with a single, literal RFC 1918 IPv4 address. A unique DNS PTR name must resolve back to exactly the same address. The collector never starts SSH, evaluates directives or rewrites settings. It refuses conflicting answers, loopback, public addresses and ambiguous aliases. The output contains only public node labels, roles, result categories and aggregate metrics.

Non-network metrics come from optional `paths` entries. Missing inputs retain the preceding values.

| Configuration key | Measurement |
|---|---|
| `queue_pending`, `queue_active` | File counts in the respective directories |
| `queue_completed` | Files modified in the past 24 hours |
| `knowledge_docs` | Markdown files, including subdirectories |
| `cluster_configs` | Files, including subdirectories |
| `dr_drill_marker` | File modification date |

The node timestamp uses UTC without a suffix for compatibility with the status page. A node-only refresh preserves `metrics_measured_at` and the earlier backup date.

## Publication safeguards

The scheduled run requires Git and an authenticated GitHub CLI with access to the portfolio repository. It checks for a clean `main` branch, the expected origin, no Git lock and no unpublished local commits. It only fast-forwards, rechecks before writing, and commits the dashboard JSON alone to a new branch. It opens a pull request and requests squash merge, allowing auto-merge if checks are still pending.

A failed run leaves local changes intact. Review the checkout and any open refresh pull request before retrying. Logs stay under `%LOCALAPPDATA%\DashboardRefresh\logs`. Never publish a local transcript or configuration. The task runs interactively and catches up after the next sign-in if it missed a scheduled run.

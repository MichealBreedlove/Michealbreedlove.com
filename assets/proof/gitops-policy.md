# GitOps Backup Policy

## Overview
Every node in the cluster auto-commits its sanitized state to GitHub daily. This creates an auditable history of infrastructure changes, enables disaster recovery, and proves operational discipline.

## Schedule
| Node | Method | Frequency | Time |
|---|---|---|---|
| Jasper (Win11) | Scheduled Task | Daily | 02:30 AM |
| Nova (Ubuntu) | systemd timer | Daily + hourly sync | 02:30 AM + hourly |
| Mira (Ubuntu) | systemd timer | Daily + hourly sync | 02:30 AM + hourly |
| Orin (Ubuntu) | systemd timer | Daily + hourly sync | 02:30 AM + hourly |

## What Gets Backed Up
- System state: kernel, uptime, disk, memory, network, listening ports
- OpenClaw status: version, service state, node connectivity
- Enabled services list
- Configuration files (sanitized)

## Data excluded by policy
- API keys, tokens, passwords (stripped by sanitize pipeline)
- SSH private keys (regenerate on restore)
- OpenClaw auth profiles (re-pair on restore)
- Session data, cookies, credentials

## CI Gate
The [public scan workflow](https://github.com/MichealBreedlove/gitops-backup-system/blob/main/.github/workflows/secret-scan.yml) checks pushes and pull requests for 11 credential patterns. A match fails the check. Merge enforcement depends on branch rules. Local sanitization runs before upload.

## Restore Procedure
1. `git clone https://github.com/MichealBreedlove/Lab.git`
2. Navigate to `nodes/<hostname>/`
3. Follow `docs/runbooks/restore.md`
4. Re-pair OpenClaw nodes
5. Verify with `oc ping` and `oc health`

## Retention
- Git history: unlimited (GitHub)
- Daily snapshots: 30 days on-disk
- Weekly reports: 12 weeks on-disk

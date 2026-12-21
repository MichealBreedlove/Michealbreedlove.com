<#
.SYNOPSIS
    Collect the four-node portfolio snapshot on Windows PowerShell 5.1 or newer.
    -NoShip reads the previous snapshot and returns the prospective JSON on stdout.
    It does not sync, switch branches, write files, start a transcript or run gh.
.DESCRIPTION
    The scheduled task reads %USERPROFILE%\.dashboard-refresh\config.json.
    Ship only the tracked dashboard snapshot from a clean, fast-forwardable main.
    Private hostnames, aliases, paths, DNS answers and probe errors stay local.
#>
[CmdletBinding()]
param(
    [string]$ConfigPath = (Join-Path $env:USERPROFILE '.dashboard-refresh\config.json'),
    [switch]$NoShip
)
$ErrorActionPreference = 'Stop'
$script:RepoName = 'MichealBreedlove/Michealbreedlove.com'
$script:Logging = $false
function Write-Step {
    param([string]$Message)
    if (-not $NoShip) { Write-Host ("[{0}] {1}" -f (Get-Date -Format 'HH:mm:ss'), $Message) }
}

function Invoke-WithRetry {
    # Retries a script block up to $MaxAttempts with exponential backoff (2s, 4s, 8s, 16s).
    param(
        [scriptblock]$Action,
        [string]$What,
        [int]$MaxAttempts = 5
    )
    for ($attempt = 1; $attempt -le $MaxAttempts; $attempt++) {
        try {
            & $Action
            return
        } catch {
            if ($attempt -eq $MaxAttempts) { throw }
            $delay = [math]::Pow(2, $attempt)
            Write-Step ("{0} failed (attempt {1}/{2}): {3} - retrying in {4}s" -f $What, $attempt, $MaxAttempts, $_.Exception.Message, $delay)
            Start-Sleep -Seconds $delay
        }
    }
}

function Invoke-Git {
    # Runs git in the repo and throws on non-zero exit so $ErrorActionPreference applies.
    param([Parameter(ValueFromRemainingArguments = $true)][string[]]$GitArgs)
    & git -C $script:RepoPath @GitArgs
    if ($LASTEXITCODE -ne 0) {
        throw "git $($GitArgs -join ' ') exited with code $LASTEXITCODE"
    }
}


function Assert-DashboardCleanMain {
    if (Test-Path -LiteralPath (Join-Path $script:RepoPath '.git\index.lock')) {
        throw 'Git is locked. Leaving the checkout unchanged.'
    }
    if ((Invoke-Git rev-parse --abbrev-ref HEAD) -ne 'main') { throw 'The dashboard checkout must be on main.' }
    if (Invoke-Git status --porcelain --untracked-files=all) { throw 'The checkout has local changes. Refresh stopped.' }
    if ((Invoke-Git remote get-url origin) -notmatch '^(?:https://github\.com/|git@github\.com:)MichealBreedlove/Michealbreedlove\.com(?:\.git)?/?$') {
        throw 'The dashboard origin does not match the portfolio repository.'
    }
}

function Sync-DashboardMain {
    Assert-DashboardCleanMain
    Invoke-WithRetry -What 'git fetch' -Action { Invoke-Git fetch origin main }
    Assert-DashboardCleanMain
    Invoke-Git merge --ff-only origin/main
    if ((Invoke-Git rev-parse HEAD) -ne (Invoke-Git rev-parse origin/main)) {
        throw 'Local main has unpublished commits. Refresh stopped.'
    }
}

try {
    if (-not $NoShip) {
        $logDir = Join-Path $env:LOCALAPPDATA 'DashboardRefresh\logs'
        if (-not (Test-Path -LiteralPath $logDir)) { New-Item -ItemType Directory -Path $logDir -Force | Out-Null }
        $logFile = Join-Path $logDir ("refresh-{0}.log" -f (Get-Date -Format 'yyyyMMdd-HHmmss'))
        Start-Transcript -Path $logFile -Force | Out-Null
        $script:Logging = $true
    }
    # Config
    # -----------------------------------------------------------------------
    $defaults = @{
        repo_path  = (Join-Path $env:USERPROFILE 'Michealbreedlove.com')
        nodes      = @(
            @{ name = 'Jasper'; role = 'Coordinator & AI Inference';   host = 'localhost' },
            @{ name = 'Nova';   role = 'Automation & Monitoring';      host = 'nova' },
            @{ name = 'Mira';   role = 'Network Analysis & Auditing';  host = 'mira' },
            @{ name = 'Orin';   role = 'Deep Analysis & Validation';   host = 'orin' }
        )
        paths      = @{
            queue_pending   = $null
            queue_active    = $null
            queue_completed = $null
            knowledge_docs  = $null
            cluster_configs = $null
            dr_drill_marker = $null
        }
    }

    if (Test-Path -LiteralPath $ConfigPath) {
        Write-Step "Loading config from $ConfigPath"
        $config = Get-Content -LiteralPath $ConfigPath -Raw | ConvertFrom-Json
    } else {
        Write-Step "No config at $ConfigPath - using built-in defaults (metrics carry forward from previous snapshot)"
        $config = New-Object psobject
    }

    function Get-ConfigValue {
        param([string]$Name, $Default)
        $prop = $config.PSObject.Properties[$Name]
        if ($null -ne $prop -and $null -ne $prop.Value) { return $prop.Value }
        return $Default
    }

    $script:RepoPath = Get-ConfigValue 'repo_path' $defaults.repo_path
    $nodesConfig     = Get-ConfigValue 'nodes'     $defaults.nodes
    $pathsConfig     = Get-ConfigValue 'paths'     (New-Object psobject -Property $defaults.paths)

    function Get-ConfiguredPath {
        # Returns the configured path only if set and it exists on disk.
        param([string]$Name)
        $prop = $pathsConfig.PSObject.Properties[$Name]
        if ($null -eq $prop -or [string]::IsNullOrWhiteSpace($prop.Value)) { return $null }
        if (-not (Test-Path -LiteralPath $prop.Value)) {
            Write-Step "WARNING: configured path '$Name' not found - carrying forward previous value"
            return $null
        }
        return $prop.Value
    }

    if (-not (Test-Path -LiteralPath $script:RepoPath)) { throw "Repo path not found: $script:RepoPath" }
    $jsonRelPath = 'assets/cluster/dashboard-data.json'
    $jsonPath    = Join-Path $script:RepoPath 'assets\cluster\dashboard-data.json'

    # -----------------------------------------------------------------------
    if (-not $NoShip) {
        Sync-DashboardMain
        $baseCommit = Invoke-Git rev-parse HEAD
    }
    . (Join-Path $PSScriptRoot 'Probe-DashboardNode.ps1')
    if (-not (Test-Path -LiteralPath $jsonPath)) { throw 'Previous snapshot not found.' }
    $prev = Get-Content -LiteralPath $jsonPath -Raw | ConvertFrom-Json

    # Publish only the fixed public labels and roles. Refuse missing, duplicate
    # or extra entries rather than writing an incomplete or misleading snapshot.
    if (@($nodesConfig).Count -ne $defaults.nodes.Count) { throw 'Expected exactly four dashboard nodes.' }
    $nodes = @()
    foreach ($public in $defaults.nodes) {
        $entry = @($nodesConfig | Where-Object { $_.name -eq $public.name })
        if ($entry.Count -ne 1) { throw 'Each public label must have exactly one configured node.' }
        $probe = Get-DashboardNodeProbe -Label $public.name -Target $entry[0].host
        Write-Step ("  {0}: {1}, {2}" -f $public.name, $probe.resolution, $probe.status)
        $nodes += [ordered]@{
            name = $public.name
            role = $public.role
            status = $probe.status
            resolution = $probe.resolution
        }
    }
    $nodesOnline = @($nodes | Where-Object { $_.status -eq 'Online' }).Count
    $nodesTotal = $nodes.Count
    $clusterStatus = if ($nodesOnline -eq $nodesTotal) { 'Healthy' }
                     elseif (@($nodes | Where-Object { $_.status -in @('Unresolved', 'Probe unavailable') }).Count) { 'Unverified' }
                     else { 'Partial' }

    # -----------------------------------------------------------------------
    # Queue metrics (file-based durable job queue)
    # -----------------------------------------------------------------------
    function Get-FileCount {
        param([string]$Path, [datetime]$Since)
        $files = Get-ChildItem -LiteralPath $Path -File -ErrorAction SilentlyContinue
        if ($PSBoundParameters.ContainsKey('Since')) {
            $files = $files | Where-Object { $_.LastWriteTime -ge $Since }
        }
        return @($files).Count
    }

    $queuePending   = $prev.queue.pending
    $queueActive    = $prev.queue.active
    $queueCompleted = $prev.queue.completed_24h

    $p = Get-ConfiguredPath 'queue_pending'
    if ($p) { $queuePending = Get-FileCount -Path $p }
    $p = Get-ConfiguredPath 'queue_active'
    if ($p) { $queueActive = Get-FileCount -Path $p }
    $p = Get-ConfiguredPath 'queue_completed'
    if ($p) { $queueCompleted = Get-FileCount -Path $p -Since (Get-Date).AddHours(-24) }

    # -----------------------------------------------------------------------
    # Knowledge metrics (shared Markdown corpus + cluster configs)
    # -----------------------------------------------------------------------
    $sharedDocs     = $prev.knowledge.shared_documents
    $clusterConfigs = $prev.knowledge.cluster_configs

    $p = Get-ConfiguredPath 'knowledge_docs'
    if ($p) { $sharedDocs = @(Get-ChildItem -LiteralPath $p -Filter '*.md' -File -Recurse -ErrorAction SilentlyContinue).Count }
    $p = Get-ConfiguredPath 'cluster_configs'
    if ($p) { $clusterConfigs = @(Get-ChildItem -LiteralPath $p -File -Recurse -ErrorAction SilentlyContinue).Count }

    # -----------------------------------------------------------------------
    # Reliability
    # -----------------------------------------------------------------------
    $today = Get-Date -Format 'yyyy-MM-dd'
    # The date the non-ping metrics were last really measured. It only moves
    # forward when a configured path was read on this run; otherwise the old
    # date is carried so status.html can say the numbers are not fresh.
    $metricsMeasuredAt = $null
    $prop = $prev.PSObject.Properties['metrics_measured_at']
    if ($null -ne $prop -and $prop.Value) { $metricsMeasuredAt = [string]$prop.Value }
    if (-not $metricsMeasuredAt) { $metricsMeasuredAt = ([string]$prev.last_updated).Substring(0, 10) }
    $anyPathRead = $false
    foreach ($name in 'queue_pending','queue_active','queue_completed','knowledge_docs','cluster_configs','dr_drill_marker') {
        if (Get-ConfiguredPath $name) { $anyPathRead = $true }
    }
    if ($anyPathRead) { $metricsMeasuredAt = $today }
    # The backup snapshot date is carried forward: this script does not verify backups.
    $lastWeeklySnapshot = $prev.reliability.last_weekly_snapshot
    $lastDrDrill = $prev.reliability.last_dr_drill
    $p = Get-ConfiguredPath 'dr_drill_marker'
    if ($p) { $lastDrDrill = (Get-Item -LiteralPath $p).LastWriteTime.ToString('yyyy-MM-dd') }

    # -----------------------------------------------------------------------
    # Build snapshot - schema must match status.html exactly.
    # last_updated is UTC with no suffix: status.html appends 'Z' before parsing.
    # -----------------------------------------------------------------------
    $snapshot = [ordered]@{
        last_updated   = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ss')
        metrics_measured_at = $metricsMeasuredAt
        nodes          = $nodes
        nodes_online   = $nodesOnline
        nodes_total    = $nodesTotal
        cluster_status = $clusterStatus
        queue          = [ordered]@{
            pending       = [int]$queuePending
            active        = [int]$queueActive
            completed_24h = [int]$queueCompleted
        }
        knowledge      = [ordered]@{
            shared_documents = [int]$sharedDocs
            cluster_configs  = [int]$clusterConfigs
        }
        orchestrator   = [ordered]@{
            status                   = $prev.orchestrator.status
            adaptive_routing_enabled = [bool]$prev.orchestrator.adaptive_routing_enabled
            autonomous_tasks_enabled = [bool]$prev.orchestrator.autonomous_tasks_enabled
        }
        capabilities   = @($prev.capabilities)
        reliability    = [ordered]@{
            last_weekly_snapshot = $lastWeeklySnapshot
            last_dr_drill        = $lastDrDrill
            snapshots_active     = [bool]$prev.reliability.snapshots_active
            recovery_bundle      = [bool]$prev.reliability.recovery_bundle
        }
    }

    # PS 5.1 ConvertTo-Json escapes & < > ' as \uXXXX - undo for a clean diff.
    $json = $snapshot | ConvertTo-Json -Depth 6
    $json = $json -replace '\\u0026', '&' -replace '\\u003c', '<' -replace '\\u003e', '>' -replace '\\u0027', "'"
    $json = $json + "`n"
    if ($NoShip) {
        Write-Output $json
        return
    }

    # Recheck after probing. Never stage unrelated files or discard user work.
    Assert-DashboardCleanMain
    if ((Invoke-Git rev-parse HEAD) -ne $baseCommit) { throw 'Checkout changed while collecting measurements.' }
    $branch = "dashboard-refresh-{0}" -f (Get-Date -Format 'yyyyMMdd-HHmmss')
    Invoke-Git checkout -b $branch
    [System.IO.File]::WriteAllText($jsonPath, $json, (New-Object System.Text.UTF8Encoding($false)))
    $title = "chore: weekly status snapshot refresh ($today)"
    Invoke-Git commit --only -m $title -- $jsonRelPath
    Invoke-WithRetry -What 'git push' -Action { Invoke-Git push -u origin $branch }
    if (Invoke-Git status --porcelain --untracked-files=all) { throw 'Checkout changed after upload. Review before merging.' }
    Invoke-Git checkout main
    & gh pr create --base main --head $branch --repo $script:RepoName --title $title --body 'Weekly node checks. Private network data excluded.'
    if ($LASTEXITCODE -ne 0) { throw 'Could not create dashboard pull request.' }
    try {
        Invoke-WithRetry -What 'gh pr merge' -MaxAttempts 4 -Action {
            & gh pr merge $branch --squash --delete-branch --repo $script:RepoName
            if ($LASTEXITCODE -ne 0) { throw 'Merge not ready.' }
        }
    } catch {
        & gh pr merge $branch --squash --auto --delete-branch --repo $script:RepoName
        if ($LASTEXITCODE -ne 0) { throw 'Could not enable auto-merge.' }
        Write-Step 'Merge queued. The previous snapshot remains live until required checks pass.'
    }
    Sync-DashboardMain
    Write-Step 'Refresh submitted. Main synchronized.'
} catch {
    if ($NoShip) { throw }
    Write-Step ("Refresh stopped. Inspect the checkout before retrying. {0}" -f $_.Exception.Message)
    exit 1
} finally {
    if ($script:Logging) { Stop-Transcript | Out-Null }
}

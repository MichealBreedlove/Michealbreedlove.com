# Offline, dependency-free checks. No network, checkout changes or local configuration required.
$ErrorActionPreference = 'Stop'
$scripts = Split-Path -Parent $PSScriptRoot
$refresh = Join-Path $scripts 'Update-DashboardData.ps1'
$root = Split-Path -Parent $scripts
$baselinePath = Join-Path $root 'assets\cluster\dashboard-data.json'
$baseJson = Get-Content -LiteralPath $baselinePath -Raw
$main = Get-Content -LiteralPath $refresh -Raw
. (Join-Path $scripts 'Probe-DashboardNode.ps1')
$passed = 0
function Assert-Check {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw "Failed: $Message" }
    $script:passed++
}
# Fictional unit-test data, not deployment addresses.
$address = '10.240.17.34'
$aliasLines = @('Host nova', "  HostName $address", '  ProxyCommand ignored', 'Host unrelated', '  Hostname elsewhere.example')
foreach ($valid in @($address, '172.16.0.2', '172.31.0.3', '192.168.7.14')) {
    Assert-Check (Test-DashboardPrivateIPv4 $valid) 'canonical private IPv4'
}
foreach ($invalid in @('127.0.0.1', '169.254.0.1', '172.15.4.4', '172.32.2.8', '192.0.2.5', '10.1', '10.0.0.09', '10.0.0.256', '0x0a000001', '::1', '::ffff:10.0.0.1', '')) {
    Assert-Check (-not (Test-DashboardPrivateIPv4 $invalid)) 'invalid, loopback or non-private address refused'
}
Assert-Check ((Get-DashboardAliasAddress Nova $aliasLines) -eq $address) 'simple alias'
Assert-Check ((Get-DashboardAliasAddress Nova @('Host = NOVA', "HostName=$address # comment")) -eq $address) 'case, whitespace and comments'
foreach ($bad in @(
    @('Host *', "HostName $address"),
    @('Host nova other', "HostName $address"),
    @('Host nova', "HostName $address", "HostName $address"),
    @('Host nova', "HostName $address", 'Host NOVA', "HostName $address"),
    @('Host nova', 'HostName 127.0.0.1'),
    @('Host nova', 'HostName %h.example'),
    @('Host nova', 'Match exec ignored', "HostName $address"),
    @('Host nova', 'Include ignored', 'Host nearby', "HostName $address"),
    @('Host other', "HostName $address")
)) {
    Assert-Check (-not (Get-DashboardAliasAddress Nova $bad)) 'refuse missing, ambiguous or indirect alias'
}

# Fakes for data sources. Only the two test targets can be resolved.
function Test-Path {
    param([string]$LiteralPath, [string]$PathType)
    if ($LiteralPath -like '*index.lock') { return $script:locked }
    return $true
}
function Get-Content {
    param([string]$LiteralPath, [switch]$Raw, [string]$ErrorAction)
    if ($LiteralPath -eq 'fixture.json') { return $fixture }
    if ($LiteralPath -eq $baselinePath) { return $baseJson }
    if ($LiteralPath -eq (Join-Path $env:USERPROFILE '.ssh\config')) { return $aliasLines }
    throw 'Unexpected file read'
}
function Resolve-DnsName {
    param([string]$Name, [string]$Type, [switch]$DnsOnly, [switch]$NoHostsFile, [switch]$QuickTimeout, [string]$ErrorAction)
    if (-not ($DnsOnly -and $NoHostsFile)) { throw 'DNS-only required' }
    $script:dnsCalls += $Name
    if ($Type -eq 'PTR') {
        if ($Name -ne '34.17.240.10.in-addr.arpa.') { throw 'Unexpected reverse name' }
        foreach ($value in $ptr) { [pscustomobject]@{Section='Answer';Type='PTR';NameHost=$value} }
    } else {
        $records = if ($Name -eq 'machine.example.') { $forward } else { $direct }
        foreach ($value in $records) { [pscustomobject]@{Section='Answer';Type='A';IPAddress=$value} }
    }
}
function Get-DashboardPingStatus {
    param([string]$Address)
    $script:pinged += $Address
    return $pingStatus
}
$direct = @()
$ptr = @('machine.example')
$forward = @($address)
$dnsCalls = @()
$pinged = @()
$pingStatus = 'Online'
$local = Get-DashboardNodeProbe Jasper localhost
Assert-Check ($local.resolution -eq 'Local' -and -not $pinged -and -not $dnsCalls) 'local collector needs no network'
$probe = Get-DashboardNodeProbe Nova missing.example
Assert-Check ($probe.resolution -eq 'Verified alias' -and $probe.status -eq 'Online' -and $pinged[0] -eq $address) 'name missing, verified fallback used'
$pinged = @()
$forward = @('10.240.17.35')
Assert-Check ((Get-DashboardNodeProbe Nova missing.example).status -eq 'Unresolved') 'mismatched forward rejected'
$forward = @($address, '10.240.17.35')
Assert-Check ((Get-DashboardNodeProbe Nova missing.example).status -eq 'Unresolved') 'ambiguous forward rejected'
$forward = @($address)
foreach ($badPtr in @(@('one.example','machine.example'), @(), @('localhost'), @('machine'))) {
    $ptr = $badPtr
    Assert-Check ((Get-DashboardNodeProbe Nova missing.example).status -eq 'Unresolved') 'ambiguous or invalid reverse rejected'
}
$ptr = @('machine.example.')
$direct = @('127.0.0.1')
Assert-Check ((Get-DashboardNodeProbe Nova missing.example).status -eq 'Unresolved') 'bad direct record cannot trigger fallback'
$direct = @($address, '10.240.17.35')
Assert-Check ((Get-DashboardNodeProbe Nova missing.example).status -eq 'Unresolved' -and -not $pinged) 'no failed verification was pinged'
$direct = @($address)
$dnsCalls = @()
$pingStatus = 'No reply'
$probe = Get-DashboardNodeProbe Nova configured.example
Assert-Check ($probe.status -eq 'No reply' -and $probe.resolution -eq 'Configured DNS' -and $dnsCalls.Count -eq 1) 'configured DNS always preferred'
$pingStatus = 'Probe unavailable'
$direct = @()
$probe = Get-DashboardNodeProbe Nova missing.example
Assert-Check ($probe.status -eq 'Probe unavailable' -and $probe.resolution -eq 'Verified alias') 'access failure distinct from unanswered ping'
Assert-Check ((Get-DashboardNodeProbe Mira missing.example).status -eq 'Unresolved') 'other labels never borrow an address'

# Complete dry run against an in-memory config. No live target or resolver.
$fixture = @{
    repo_path = $root
    nodes = @(
        @{ name='Jasper'; host='localhost'; role='internal role' },
        @{ name='Nova'; host='none.example'; role='internal role' },
        @{ name='Mira'; host='none.example'; role='internal role' },
        @{ name='Orin'; host='none.example'; role='internal role' }
    )
    paths = @{}
} | ConvertTo-Json -Depth 4
$ptr = @()
function git { throw 'Unexpected git operation' }
function gh { throw 'Unexpected gh operation' }
function Start-Transcript { throw 'Unexpected log' }
$json = & $refresh -NoShip -ConfigPath 'fixture.json'
$data = $json | ConvertFrom-Json
Assert-Check ($data.nodes_online -eq 1 -and $data.nodes_total -eq 4 -and $data.cluster_status -eq 'Unverified') 'dry-run totals'
Assert-Check ($data.metrics_measured_at -eq ($baseJson | ConvertFrom-Json).metrics_measured_at) 'historical metric date retained'
Assert-Check ($json -notmatch 'none\.example|internal role|10\.240|\.ssh|localhost') 'private inputs omitted'
Assert-Check ((Microsoft.PowerShell.Management\Get-Content -LiteralPath $baselinePath -Raw) -ceq $baseJson) 'snapshot unchanged'
Assert-Check ($main -notmatch 'reset --hard|Remove-Item|git add -A|branch -D') 'no forced cleanup or indiscriminate staging'
Assert-Check ($main -match 'merge --ff-only' -and $main -match 'commit --only' -and $main -match 'status --porcelain') 'protect local checkout'
# Execute the same checkout guards with inert Git responses.
$errors = $null
$ast = [Management.Automation.Language.Parser]::ParseInput($main, [ref]$null, [ref]$errors)
Assert-Check (-not $errors) 'refresh parses'
foreach ($fn in @('Assert-DashboardCleanMain','Sync-DashboardMain','Invoke-WithRetry')) {
    $def = $ast.Find({
        param($item)
        $item -is [Management.Automation.Language.FunctionDefinitionAst] -and $item.Name -eq $fn
    }, $false)
    Set-Item -Path "Function:\$fn" -Value $def.Body.GetScriptBlock()
}
$RepoPath = $root
$locked = $false
$dirty = $false
$branch = 'main'
$origin = 'https://github.com/MichealBreedlove/Michealbreedlove.com.git'
$commits = @()
$headRef = 'current'
function Invoke-Git {
    $line = $args -join ' '
    $script:commits += $line
    switch ($line) {
        'rev-parse --abbrev-ref HEAD' { return $branch }
        'status --porcelain --untracked-files=all' { if ($dirty) { return '?? local' }; return }
        'remote get-url origin' { return $origin }
        'fetch origin main' { return }
        'merge --ff-only origin/main' { return }
        'rev-parse HEAD' { return $headRef }
        'rev-parse origin/main' { return 'current' }
        default { throw "Unexpected git operation $line" }
    }
}
Sync-DashboardMain
Assert-Check ($commits -contains 'fetch origin main' -and $commits -contains 'merge --ff-only origin/main') 'clean checkout syncs'
foreach ($scenario in @('lock', 'dirty', 'branch', 'remote', 'ahead')) {
    $locked = $scenario -eq 'lock'
    $dirty = $scenario -eq 'dirty'
    $branch = if ($scenario -eq 'branch') { 'personal' } else { 'main' }
    $origin = if ($scenario -eq 'remote') { 'elsewhere' } else { 'git@github.com:MichealBreedlove/Michealbreedlove.com.git' }
    $headRef = if ($scenario -eq 'ahead') { 'private-commit' } else { 'current' }
    $commits = @()
    $refused = $false
    try { Sync-DashboardMain } catch { $refused = $true }
    Assert-Check ($refused) "guard refused $scenario"
    if ($scenario -ne 'ahead') { Assert-Check ($commits -notcontains 'fetch origin main') "no fetch on $scenario" }
}

Write-Output "$passed dashboard checks passed."

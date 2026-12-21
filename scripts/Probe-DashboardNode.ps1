# Windows PowerShell 5.1. Only the final probe object is intended for publication.
function Test-DashboardPrivateIPv4 {
    param([string]$Address)
    # TryParse alone also accepts abbreviated, integer and hexadecimal spellings.
    $ip = $null
    if (-not [Net.IPAddress]::TryParse($Address, [ref]$ip) -or
        $ip.AddressFamily -ne [Net.Sockets.AddressFamily]::InterNetwork -or
        $ip.ToString() -cne $Address) { return $false }
    $bytes = $ip.GetAddressBytes()
    return ($bytes[0] -eq 10 -or
        ($bytes[0] -eq 172 -and $bytes[1] -ge 16 -and $bytes[1] -le 31) -or
        ($bytes[0] -eq 192 -and $bytes[1] -eq 168))
}

function Get-DashboardAliasAddress {
    param([string]$Label, [string[]]$Lines)
    if ($Label -notin @('Nova', 'Mira', 'Orin')) { return }
    # Parse a deliberately small data subset. Never launch SSH or evaluate
    # includes, Match commands, variables, substitutions or other directives.
    $found = 0
    $selected = $false
    $hasPattern = $false
    $candidate = $null
    foreach ($raw in $Lines) {
        $line = ($raw -replace '\s*#.*$', '').Trim()
        if ($line -match '^Host(?:\s*=\s*|\s+)(.+)$') {
            $aliases = $Matches[1].Trim()
            $selected = $aliases -eq $Label
            $hasPattern = $aliases -match '[*?!]'
            if ($selected) {
                $found++
                if ($found -gt 1) { return }
            } elseif (($aliases -split '\s+') -contains $Label) {
                return # ambiguous multi-alias stanza
            }
        } elseif ($line -match '^(?:Match|Host)(?:\s|=|$)') {
            $selected = $false
            $hasPattern = $false
        } elseif ($line -match '^HostName(?:\s*=\s*|\s+|$)(.*)$') {
            if ($hasPattern) { return } # cannot prove a wildcard maps uniquely
            if (-not $selected) { continue }
            $value = $Matches[1].Trim()
            if ($null -ne $candidate -or -not (Test-DashboardPrivateIPv4 $value)) { return }
            $candidate = $value
        }
    }
    if ($found -eq 1 -and $candidate) { return $candidate }
}

function Get-DashboardDnsAnswers {
    param([string]$Query, [ValidateSet('A', 'PTR')][string]$Kind)
    # No hosts file, NetBIOS or LLMNR. Keep addresses and DNS errors private.
    $answers = Resolve-DnsName -Name $Query -Type $Kind -DnsOnly -NoHostsFile -QuickTimeout -ErrorAction Stop
    foreach ($record in $answers) {
        if ($record.Section -ne 'Answer' -or [string]$record.Type -ne $Kind) { continue }
        if ($Kind -eq 'PTR') { $record.NameHost } else { $record.IPAddress }
    }
}

function Get-DashboardVerifiedFallback {
    param([string]$Label)
    try {
        $configFile = Join-Path $env:USERPROFILE '.ssh\config'
        if (-not (Test-Path -LiteralPath $configFile -PathType Leaf)) { return }
        $lines = Get-Content -LiteralPath $configFile -ErrorAction Stop
        $candidate = Get-DashboardAliasAddress -Label $Label -Lines $lines
        if (-not $candidate) { return }
        $octets = $candidate.Split('.')
        [array]::Reverse($octets)
        $reverse = ($octets -join '.') + '.in-addr.arpa.'
        $names = @(Get-DashboardDnsAnswers $reverse PTR | Sort-Object -Unique)
        if ($names.Count -ne 1 -or -not $names[0]) { return }
        $fqdn = $names[0] -replace '\.$',''
        if ($fqdn -notmatch '\.' -or $fqdn -match '(^|\.)localhost$' -or
            [Uri]::CheckHostName($fqdn) -ne [UriHostNameType]::Dns) { return }
        $forward = @(Get-DashboardDnsAnswers ($fqdn + '.') A | Sort-Object -Unique)
        if ($forward.Count -eq 1 -and $forward[0] -ceq $candidate) { return $candidate }
    } catch {
        # An unsupported resolver, unavailable file or failed check is not evidence of an outage.
        return
    }
}

function Get-DashboardPingStatus {
    param([string]$Address)
    $ping = $null
    try {
        # Ping the checked address directly. This avoids another name lookup
        # and does not require the WMI permissions used by Test-Connection in 5.1.
        $ping = New-Object System.Net.NetworkInformation.Ping
        foreach ($attempt in 1..2) {
            $reply = $ping.Send([Net.IPAddress]::Parse($Address), 1500)
            if ($reply.Status -eq [Net.NetworkInformation.IPStatus]::Success) { return 'Online' }
            if ([string]$reply.Status -notin @('TimedOut', 'DestinationHostUnreachable', 'DestinationNetworkUnreachable')) {
                return 'Probe unavailable'
            }
        }
        return 'No reply'
    } catch {
        return 'Probe unavailable'
    } finally {
        if ($null -ne $ping) { $ping.Dispose() }
    }
}

function Get-DashboardNodeProbe {
    param([string]$Label, [string]$Target)
    $result = [ordered]@{ status = 'Unresolved'; resolution = 'Unverified' }
    if ($Label -eq 'Jasper' -and $Target -in @('localhost', $env:COMPUTERNAME)) {
        $result.status = 'Online'
        $result.resolution = 'Local'
        return $result
    }
    if ($Label -notin @('Nova', 'Mira', 'Orin') -or [string]::IsNullOrWhiteSpace($Target) -or
        $Target -in @('localhost', $env:COMPUTERNAME)) { return $result }

    if (Test-DashboardPrivateIPv4 $Target) {
        $address = $Target
        $result.resolution = 'Configured address'
    } elseif ([Uri]::CheckHostName($Target) -eq [UriHostNameType]::Dns -and $Target -notmatch '^[\d.]+$') {
        try {
            $answers = @(Get-DashboardDnsAnswers $Target A | Sort-Object -Unique)
        } catch {
            $answers = @()
        }
        if ($answers.Count -eq 0) {
            $address = Get-DashboardVerifiedFallback -Label $Label
            if (-not $address) { return $result }
            $result.resolution = 'Verified alias'
        } elseif ($answers.Count -eq 1 -and (Test-DashboardPrivateIPv4 $answers[0])) {
            $address = $answers[0]
            $result.resolution = 'Configured DNS'
        } else {
            return $result # never replace an ambiguous or disallowed direct answer
        }
    } else {
        return $result
    }
    $result.status = Get-DashboardPingStatus -Address $address
    return $result
}

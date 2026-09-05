Set-StrictMode -Version 2.0
$script:Events = New-Object 'Collections.Generic.List[string]'
function Write-InstallerStatus {
    [CmdletBinding()]
    param([Parameter(Mandatory)][ValidatePattern('\A[A-Za-z]{1,8}\z')][string]$State, [Parameter(Mandatory)][string]$Message)
    $badge = $State.ToUpperInvariant().PadLeft([int][math]::Floor((8 + $State.Length) / 2)).PadRight(8)
    $prefix = '[{0:HH:mm:ss}] [{1}] ' -f [datetime]::Now, $badge
    $script:Events.Add($prefix + $Message)
    foreach ($part in [regex]::Matches(($Message -replace '[^\x20-\x7e]', '?'), '.{1,56}(?:\s|$)|.{56}')) {
        Write-Host ($prefix + $part.Value.TrimEnd())
        $prefix = ' ' * 22
    }
}
function Read-InstallerSelection {
    [CmdletBinding()]
    param([Parameter(Mandatory)][hashtable]$Options, [scriptblock]$ReadLine = { param($prompt) Read-Host $prompt })
    $selected = $Options.Clone()
    $groups = @('DotNet', 'VisualCpp', 'DirectX')
    $enabled = @($groups)
    $feedback = ''
    while ($true) {
        try { [Console]::Clear() } catch { $null = $_ }
        for ($index = 0; $index -lt 3; $index++) {
            Write-InstallerStatus Info ('[{0}] {1}: {2}' -f ($index + 1), $groups[$index], ($enabled -contains $groups[$index]))
        }
        Write-InstallerStatus Info ("[4] .NET: $($selected['DotNetChannels']) | [5] C++: $($selected['VisualCppVersions'])")
        Write-InstallerStatus Info ("[K] Keep files: $($selected['KeepDownloads']) | [A] Reset | [Q] Cancel | ENTER: Install")
        if ($feedback) { Write-InstallerStatus Failed $feedback }
        $value = & $ReadLine 'Selection'
        if ($null -eq $value) { throw 'Input ended; use explicit options.' }
        $feedback = ''
        try {
            switch -Regex (([string]$value).Trim()) {
                '^Q$' { return $selected + @{ Cancelled = $true } }
                '^[1-3]$' {
                    $group = $groups[[int]$matches[0] - 1]
                    $enabled = if ($enabled -contains $group) { @($enabled | Where-Object { $_ -ne $group }) } else { @($enabled) + $group }
                }
                '^[45]$' {
                    if ($enabled -notcontains $groups[[int]$matches[0] - 4]) { throw 'Enable that group first.' }
                    $key = @('DotNetChannels', 'VisualCppVersions')[[int]$matches[0] - 4]
                    $trial = @{ Components = 'All'; $key = (& $ReadLine 'Versions (All or comma-separated)') }
                    $selected[$key] = (Resolve-RuntimeOption -Options $trial)[$key]
                }
                '^K$' { $selected['KeepDownloads'] = -not $selected['KeepDownloads'] }
                '^A$' {
                    $enabled = @($groups)
                    $selected['DotNetChannels'], $selected['VisualCppVersions'] = 'All', 'All'
                }
                '^$' {
                    $selected['Components'] = @($groups | Where-Object { $enabled -contains $_ }) -join ','
                    if ($enabled -notcontains 'DotNet') { $selected['DotNetChannels'] = 'All' }
                    if ($enabled -notcontains 'VisualCpp') { $selected['VisualCppVersions'] = 'All' }
                    return (Resolve-RuntimeOption -Options $selected) + @{ Cancelled = $false }
                }
                default { throw 'Unknown selection.' }
            }
        }
        catch { $feedback = $_.Exception.Message }
    }
}
function Write-InstallerHelp {
    [CmdletBinding()]
    param()
    @('.\Install.ps1 [options] (default: menu)',
        '-Components All|DotNet,VisualCpp,DirectX; -ExcludeComponents <groups>',
        '-DotNetChannels All|8.0,10.0',
        '-VisualCppVersions All|2005,2008,2010,2012,2013,v14',
        '-KeepDownloads; -ReportPath <folder or .txt>; -h|-Help|--help',
        'Automatic architecture; no automatic restart.',
        'Exit: 0 OK, 1 failed, 2 cancelled, 3010 restart.') | ForEach-Object { Write-Host $_ }
}
function Complete-InstallerRun {
    [CmdletBinding()]
    param([hashtable]$Run, [hashtable]$Options, [scriptblock]$ReadKey = { [Console]::ReadKey($true).KeyChar }, [scriptblock]$ReadLine = { param($prompt) Read-Host $prompt })
    $code = [int]$Run['ExitCode']
    Write-InstallerStatus Info ("Completed $($Run['Completed'])/$($Run['Planned']) | Exit $code | Restart: $($Run['RestartRequired'])")
    Write-InstallerStatus Info ("Downloads: $($Run['Cleanup']) | $($Run['Failure'])")
    $path = [string]$Options['ReportPath']
    while ($path -or $Options['InteractiveSession']) {
        if (-not $path) {
            Write-InstallerStatus Info '[R] Save report; any other key exits.'
            if ([string](& $ReadKey) -ine 'R') { break }
            $path = [string](& $ReadLine 'Report path (blank: profile)')
        }
        try {
            $path = $path.Trim()
            if (-not $path) { $path = [string]$Options['DefaultReportDirectory'] }
            $path = [IO.Path]::GetFullPath([Environment]::ExpandEnvironmentVariables($path.Trim('"')))
            if ((Test-Path -LiteralPath $path -PathType Container) -or -not [IO.Path]::GetExtension($path)) {
                $path = Join-Path $path ('Runtime-{0:yyyyMMdd-HHmmss}.txt' -f [datetime]::Now)
            }
            if ([IO.Path]::GetExtension($path) -ne '.txt') { throw 'Reports require a .txt filename.' }
            $null = [IO.Directory]::CreateDirectory((Split-Path -Parent $path))
            $lines = @($Run.Keys | Sort-Object | ForEach-Object { '{0}: {1}' -f $_, (@($Run[$_]) -join ', ') }) + 'EVENTS' + $script:Events.ToArray()
            $text = (($lines | ForEach-Object { $_ -replace '[\x00-\x1f\x7f]', ' ' }) -join "`r`n") + "`r`n"
            foreach ($entry in @(@($Options['DefaultReportDirectory'], '%USERPROFILE%'), @([IO.Path]::GetTempPath(), '%TEMP%'))) {
                $root = ([string]$entry[0]).TrimEnd([char[]]'\/')
                if ($root) { $text = [regex]::Replace($text, [regex]::Escape($root), $entry[1], 'IgnoreCase') }
            }
            # Malformed URLs may hide credentials after spaces.
            $text = $text -replace '(?im)\b[a-z][a-z0-9+.-]*://[^\r\n]*[@?#][^\r\n]*', '[REDACTED URL]'
            $bytes = [Text.Encoding]::UTF8.GetBytes($text)
            $stream = [IO.File]::Open($path, 'CreateNew', 'Write', 'None')
            try { $stream.Write($bytes, 0, $bytes.Length) }
            finally { $stream.Dispose() }
            Write-InstallerStatus Ok "Report saved: $path"
            if ($Options['InteractiveSession']) {
                Write-InstallerStatus Info 'Press any key to exit.'
                $null = & $ReadKey
            }
            break
        }
        catch {
            Write-InstallerStatus Failed $_.Exception.Message
            if (-not $Options['InteractiveSession']) { return 1 }
        }
        $path = ''
    }
    return $code
}
Export-ModuleMember -Function Write-InstallerStatus, Read-InstallerSelection, Write-InstallerHelp, Complete-InstallerRun

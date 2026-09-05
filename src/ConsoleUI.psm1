Set-StrictMode -Version 2.0
$script:Log = [Collections.Generic.List[string]]::new()
function Write-Row([string]$Text, [ConsoleColor]$Color = 'Gray') {
    Write-Host ('  ' + ($Text -replace '[^\x20-\x7e]', '?' -replace '\A(.{65}).{4,}\z', '$1...')) -ForegroundColor $Color
}
function Write-InstallerStatus([Parameter(Mandatory)][ValidatePattern('\A[A-Za-z]{1,8}\z')][string]$State, [Parameter(Mandatory)][string]$Message) {
    $badge = $State.ToUpperInvariant().PadLeft([int][math]::Floor((8 + $State.Length) / 2)).PadRight(8)
    $prefix = '[{0:HH:mm:ss}] [{1}] ' -f [datetime]::Now, $badge
    $script:Log.Add($prefix + $Message)
    foreach ($part in [regex]::Matches(($Message -replace '[^\x20-\x7e]', '?'), '.{1,56}(?:\s|$)|.{56}')) {
        Write-Host ($prefix + $part.Value.TrimEnd())
        $prefix = ' ' * 22
    }
}
function Read-InstallerSelection([Parameter(Mandatory)][hashtable]$Options, [scriptblock]$ReadLine = { Read-Host $args[0] }) {
    $menu = $Options.Clone()
    $groups = 'DotNet','VisualCpp','DirectX'
    $enabled = $groups
    $notice = ''
    while ($true) {
        try { [Console]::Clear() } catch { $null = $_ }
        Write-Row
        Write-Row 'MICROSOFT RUNTIME INSTALLER' Cyan
        Write-Row 'Choose your packages. Press a number to change a selection.'
        Write-Row ('-' * 66) DarkCyan
        Write-Row 'PACKAGES' Cyan
        foreach ($i in 0..2) {
            $on = $enabled -contains $groups[$i]
            Write-Row ('[{0}]  [{1}]  {2}' -f ($i + 1), @(' ','x')[[int]$on], @('.NET SDKs','Visual C++ runtimes','DirectX June 2010')[$i]) @('Gray','Green')[[int]$on]
        }
        Write-Row
        Write-Row 'VERSIONS' Cyan
        Write-Row ("[4]  .NET channels       $($menu['DotNetChannels'] -join ', ')")
        Write-Row ("[5]  Visual C++          $($menu['VisualCppVersions'] -join ', ')")
        Write-Row
        Write-Row ('[K]  Keep downloads      ' + @('OFF - clean up after installation','ON - retain installer files')[[int][bool]$menu['KeepDownloads']])
        Write-Row ('-' * 66) DarkCyan
        Write-Row ("[ENTER] Install ($($enabled.Count) groups)    [A] Reset    [Q] Quit") White
        if ($notice) { Write-Row $notice Yellow }
        $value = & $ReadLine '  Choice'
        if ($null -eq $value) { throw 'Input ended.' }
        $notice = ''
        try {
            switch -Regex (([string]$value).Trim()) {
                '^Q$' { return $menu + @{ Cancelled = $true } }
                '^[1-3]$' {
                    $group = $groups[[int]$matches[0] - 1]
                    $enabled = @(if ($enabled -contains $group) { $enabled | Where-Object { $_ -ne $group } } else { $enabled; $group })
                }
                '^[45]$' {
                    if ($enabled -notcontains $groups[[int]$matches[0] - 4]) { throw 'Enable that group first.' }
                    $key = @('DotNetChannels', 'VisualCppVersions')[[int]$matches[0] - 4]
                    $trial = @{ Components = 'All'; $key = (& $ReadLine 'Versions (All or comma list)') }
                    $menu[$key] = (Resolve-RuntimeOption $trial)[$key]
                }
                '^K$' { $menu.KeepDownloads = -not $menu['KeepDownloads'] }
                '^A$' { $enabled = $groups; $menu.DotNetChannels, $menu.VisualCppVersions = 'All', 'All' }
                '^$' {
                    $menu.Components = $enabled
                    if ($enabled -notcontains 'DotNet') { $menu.DotNetChannels = 'All' }
                    if ($enabled -notcontains 'VisualCpp') { $menu.VisualCppVersions = 'All' }
                    return (Resolve-RuntimeOption $menu) + @{ Cancelled = $false }
                }
                default { throw 'Unknown key.' }
            }
        } catch { $notice = $_.Exception.Message }
    }
}
function Write-InstallerHelp {
    Write-Host @'
.\Install.ps1 [options]
-Components All|DotNet,VisualCpp,DirectX; -ExcludeComponents <groups>
-DotNetChannels All|8.0,10.0
-VisualCppVersions All|2005,2008,2010,2012,2013,v14
-KeepDownloads; -ReportPath <path>; -h|-Help|--help
Auto architecture; no auto restart.
Exit: 0 OK, 1 failed, 2 cancelled, 3010 restart.
'@
}
function Complete-InstallerRun([hashtable]$Run, [hashtable]$Options, [scriptblock]$ReadKey = { [Console]::ReadKey($true).KeyChar }, [scriptblock]$ReadLine = { Read-Host $args[0] }) {
    $code = [int]$Run['ExitCode']
    Write-InstallerStatus Info ("Completed $($Run['Completed'])/$($Run['Planned']) | Exit $code | Restart: $($Run['RestartRequired'])")
    Write-InstallerStatus Info ("Downloads: $($Run['Cleanup']) | $($Run['Failure'])")
    $path = [string]$Options['ReportPath']
    while ($path -or $Options['InteractiveSession']) {
        if (-not $path) {
            Write-InstallerStatus Info '[R] Save report; any other key exits.'
            if ([string](& $ReadKey) -ine 'R') { break }
            $path = [string](& $ReadLine 'Report path (blank: home)')
        }
        try {
            $path = $path.Trim()
            if (-not $path) { $path = [string]$Options['DefaultReportDirectory'] }
            $path = [IO.Path]::GetFullPath([Environment]::ExpandEnvironmentVariables($path.Trim('"')))
            if ((Test-Path -LiteralPath $path -PathType Container) -or -not [IO.Path]::GetExtension($path)) {
                $path = Join-Path $path ('Runtime-{0:yyyyMMdd-HHmmss}.txt' -f [datetime]::Now)
            }
            if ([IO.Path]::GetExtension($path) -ne '.txt') { throw 'Use a .txt report path.' }
            $null = [IO.Directory]::CreateDirectory((Split-Path -Parent $path))
            $lines = @($Run.Keys | Sort-Object | ForEach-Object { '{0}: {1}' -f $_, (@($Run[$_]) -join ', ') }) + 'EVENTS' + $script:Log.ToArray()
            $text = (($lines -replace '[\x00-\x1f\x7f]', ' ') -join "`r`n") + "`r`n"
            foreach ($entry in @(@($Options['DefaultReportDirectory'], '%USERPROFILE%'), @([IO.Path]::GetTempPath(), '%TEMP%'))) {
                $root = ([string]$entry[0]).TrimEnd([char[]]'\/')
                if ($root) { $text = $text -replace [regex]::Escape($root), $entry[1] }
            }
            # Malformed URLs may hide credentials after spaces.
            $text = $text -replace '(?im)\b[a-z][a-z0-9+.-]*://[^\r\n]*[@?#][^\r\n]*', '[REDACTED URL]'
            $stream = [IO.StreamWriter]::new([IO.File]::Open($path, 'CreateNew', 'Write', 'None'))
            try { $stream.Write($text) } finally { $stream.Dispose() }
            Write-InstallerStatus Ok "Report saved: $path"
            if ($Options['InteractiveSession']) { Write-InstallerStatus Info 'Any key exits.'; $null = & $ReadKey }
            break
        } catch {
            Write-InstallerStatus Failed $_.Exception.Message
            if (-not $Options['InteractiveSession']) { return 1 }
        }
        $path = ''
    }
    $code
}
Export-ModuleMember -Function Write-InstallerStatus, Read-InstallerSelection, Write-InstallerHelp, Complete-InstallerRun

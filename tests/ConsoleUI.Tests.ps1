#Requires -Version 5.1
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '../src/RuntimeInstaller.psm1') -Force
Import-Module (Join-Path $PSScriptRoot '../src/ConsoleUI.psm1') -Force
$script:Failed = 0
$script:Checked = 0
function Assert-Condition {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw $Message }
}
function Invoke-Check {
    param([string]$Name, [scriptblock]$Action)
    $script:Checked++
    try { & $Action; Write-Host "PASS $Name" }
    catch { $script:Failed++; Write-Host "FAIL ${Name}: $($_.Exception.Message)" }
}
function Get-InputProvider {
    param([string[]]$Values)
    $queue = New-Object 'Collections.Generic.Queue[string]'
    foreach ($value in $Values) { $queue.Enqueue($value) }
    return { if ($queue.Count -eq 0) { throw 'Unexpected prompt.' }; $queue.Dequeue() }.GetNewClosure()
}
function Get-ConsoleText {
    param([scriptblock]$Action)
    $builder = New-Object Text.StringBuilder
    foreach ($record in @(& $Action 6>&1)) {
        if ($record -isnot [Management.Automation.InformationRecord]) { continue }
        $null = $builder.Append([string]$record.MessageData.Message)
        if (-not $record.MessageData.NoNewLine) { $null = $builder.AppendLine() }
    }
    return $builder.ToString()
}
$temp = Join-Path ([IO.Path]::GetTempPath()) ('msri-ui-tests-' + [guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Path $temp
$options = @{ Components = 'All'; DotNetChannels = 'All'; VisualCppVersions = 'All'; KeepDownloads = $false; InteractiveSession = $false; DefaultReportDirectory = $temp; ReportPath = '' }
$run = @{ ExitCode = 0; Completed = 2; Planned = 2; RestartRequired = $false; Cleanup = 'Removed'; Failure = ''; Architecture = 'x64'; Started = [datetimeoffset]::Now; SourceRevision = 'fixture'; Packages = @('Example package') }
try {
    Invoke-Check 'status is ASCII, fixed width, and centered' {
        $text = Get-ConsoleText { Write-InstallerStatus -State Info -Message (('long ' * 30) + [char]27 + '[31m' + [char]0xe9) }
        Assert-Condition ($text -match '\[  INFO  \]') 'Status badge changed.'
        foreach ($line in $text -split '\r?\n') {
            Assert-Condition ($line.Length -le 78 -and $line -notmatch '[^\x20-\x7e]') 'Unsafe or overwide console line.'
        }
        $rejected = $false
        try { Write-InstallerStatus -State ('I' + [char]27 + 'NFO') -Message 'Fixture' 6>$null }
        catch { $rejected = $true }
        Assert-Condition $rejected 'Terminal control accepted inside status badge.'
    }
    Invoke-Check 'default and cancelled menus preserve option values' {
        $selected = Read-InstallerSelection -Options $options -ReadLine (Get-InputProvider @('')) 6>$null
        Assert-Condition ($selected -is [hashtable] -and -not $selected['Cancelled']) 'Menu contract changed.'
        Assert-Condition (($selected['Components'] -join ',') -match 'DotNet') 'Default components lost.'
        $cancelled = Read-InstallerSelection -Options $options -ReadLine (Get-InputProvider @('K', 'Q')) 6>$null
        Assert-Condition ($cancelled['Cancelled'] -and $cancelled['KeepDownloads']) 'Cancel or keep selection failed.'
        Assert-Condition (-not $options['KeepDownloads']) 'Menu mutated caller options before confirmation.'
    }
    Invoke-Check 'filters reject duplicates, blank input, and disabled groups' {
        $selected = Read-InstallerSelection -Options $options -ReadLine (Get-InputProvider @('1', '4', '1', '4', '', '4', '8.0,10.0', '5', 'v14,V14', '3', '')) 6>$null
        Assert-Condition (($selected['Components'] -join ',') -notmatch 'DirectX') 'Component toggle failed.'
        Assert-Condition (($selected['DotNetChannels'] -join ',') -eq '8.0,10.0') 'Valid filter lost.'
        Assert-Condition (($selected['VisualCppVersions'] -join ',') -eq 'All') 'Duplicate filter accepted.'
    }
    Invoke-Check 'all-off confirmation fails and reset restores groups' {
        $selected = Read-InstallerSelection -Options $options -ReadLine (Get-InputProvider @('1', '2', '3', '', 'A', '')) 6>$null
        Assert-Condition (($selected['Components'] -join ',') -match 'DirectX') 'Empty plan accepted or reset failed.'
    }
    Invoke-Check 'help preserves every public option and exit meaning' {
        $text = Get-ConsoleText { Write-InstallerHelp }
        foreach ($word in @('-Components', '-ExcludeComponents', '-DotNetChannels', '-VisualCppVersions', '-KeepDownloads', '-ReportPath', '3010')) {
            Assert-Condition ($text.Contains($word)) "Missing help: $word"
        }
    }
    Invoke-Check 'completion returns the actual exit code without interactive input' {
        foreach ($code in @(0, 1, 2, 3010)) {
            $sample = $run.Clone()
            $sample['ExitCode'] = $code
            $actual = Complete-InstallerRun -Run $sample -Options $options -ReadKey { throw 'Unexpected key request.' } 6>$null
            Assert-Condition ($actual -eq $code) "Exit $code changed."
        }
    }
    Invoke-Check 'report normalizes paths and redacts malformed URL credentials' {
        $reportOptions = $options.Clone()
        $reportOptions['ReportPath'] = Join-Path $temp 'private.txt'
        $reportRun = $run.Clone()
        $reportRun['Failure'] = "Profile $temp and temp $([IO.Path]::GetTempPath()) https://user:DEMO`nPASSWORD@example.invalid/file?token=DEMO QUERY"
        Write-InstallerStatus Failed 'ftp://user:DEMO_SECRET@example.invalid/file' 6>$null
        $code = Complete-InstallerRun -Run $reportRun -Options $reportOptions 6>$null
        $text = [IO.File]::ReadAllText($reportOptions['ReportPath'])
        Assert-Condition ($code -eq 0 -and $text.Contains('Example package') -and $text.Contains('EVENTS')) 'Report context or events lost.'
        Assert-Condition (-not $text.Contains($temp) -and $text -notmatch 'DEMO|PASSWORD|SECRET|QUERY') 'Private report data leaked.'
        Assert-Condition ($text.Contains('%USERPROFILE%') -or $text.Contains('%TEMP%')) 'Path normalization missing.'
    }
    Invoke-Check 'automated reports never overwrite and report failure returns one' {
        $reportOptions = $options.Clone()
        $reportOptions['ReportPath'] = Join-Path $temp 'existing.txt'
        [IO.File]::WriteAllText($reportOptions['ReportPath'], 'keep me')
        $code = Complete-InstallerRun -Run $run -Options $reportOptions 6>$null
        Assert-Condition ($code -eq 1 -and [IO.File]::ReadAllText($reportOptions['ReportPath']) -ceq 'keep me') 'Existing report overwritten or failure hidden.'
    }
    Invoke-Check 'interactive report failure retries and then waits for exit' {
        $interactive = $options.Clone()
        $interactive['InteractiveSession'] = $true
        $path = Join-Path $temp 'retry.txt'
        $code = Complete-InstallerRun -Run $run -Options $interactive -ReadKey (Get-InputProvider @('R', 'R', 'x')) -ReadLine (Get-InputProvider @('bad.csv', $path)) 6>$null
        Assert-Condition ($code -eq 0 -and (Test-Path -LiteralPath $path)) 'Interactive retry failed.'
        $code = Complete-InstallerRun -Run $run -Options $interactive -ReadKey { 'x' } -ReadLine { throw 'Unexpected report prompt.' } 6>$null
        Assert-Condition ($code -eq 0) 'Any-key exit changed result.'
    }
    Invoke-Check 'default report name collision permits choosing another path' {
        $interactive = $options.Clone()
        $interactive['InteractiveSession'] = $true
        $path = Join-Path $temp 'chosen.txt'
        foreach ($offset in -1..60) {
            $existing = Join-Path $temp ('Runtime-{0:yyyyMMdd-HHmmss}.txt' -f [datetime]::Now.AddSeconds($offset))
            [IO.File]::WriteAllText($existing, 'keep me')
        }
        $code = Complete-InstallerRun -Run $run -Options $interactive -ReadKey (Get-InputProvider @('R', 'R', 'x')) -ReadLine (Get-InputProvider @('   ', $path)) 6>$null
        Assert-Condition ($code -eq 0 -and (Test-Path -LiteralPath $path)) 'Alternate report path failed.'
        foreach ($existing in Get-ChildItem -LiteralPath $temp -Filter 'Runtime-*.txt') {
            Assert-Condition ([IO.File]::ReadAllText($existing.FullName) -ceq 'keep me') 'Colliding default report was overwritten.'
        }
    }
}
finally { Remove-Item -LiteralPath $temp -Recurse -Force }
Write-Host ("ConsoleUI: {0} checks, {1} failures" -f $script:Checked, $script:Failed)
if ($script:Failed) { exit 1 }

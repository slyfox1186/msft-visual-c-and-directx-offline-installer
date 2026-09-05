#Requires -Version 5.1
[CmdletBinding()]
param(
    [string[]]$Components = 'All', [string[]]$ExcludeComponents,
    [string[]]$DotNetChannels = 'All', [string[]]$VisualCppVersions = 'All',
    [switch]$KeepDownloads, [string]$ReportPath,
    [switch]$InteractiveSession, [string]$DefaultReportDirectory,
    [ValidatePattern('\A(?:[a-f0-9]{40})?\z')][string]$SourceRevision,
    [Alias('h','Help')][switch]$ShowHelp,
    [Parameter(ValueFromRemainingArguments = $true)][string[]]$RemainingArguments
)
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
Import-Module "$PSScriptRoot/src/ConsoleUI.psm1" -Force
Import-Module "$PSScriptRoot/src/RuntimeInstaller.psm1" -Force
try {
    if ($RemainingArguments) {
        if ($RemainingArguments.Count -ne 1 -or $RemainingArguments[0] -cne '--help') { throw 'Unknown argument.' }
        $ShowHelp = $true
    }
    if ($ShowHelp) { Write-InstallerHelp; exit 0 }
    $options = @{} + $PSBoundParameters
    $options.Remove('ShowHelp')
    $options.Remove('RemainingArguments')
    $selected = @($options.Keys | Where-Object { $_ -in @('Components','ExcludeComponents','DotNetChannels','VisualCppVersions') }).Count
    if ($selected) { $options = Resolve-RuntimeOption $options }
    $options.KeepDownloads = [bool]$KeepDownloads
    if ([Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT) { throw 'This installer supports Windows only.' }
    if ($ReportPath) { $options.ReportPath = [IO.Path]::GetFullPath([Environment]::ExpandEnvironmentVariables($ReportPath)) }
    if (-not $DefaultReportDirectory) { $options.DefaultReportDirectory = [Environment]::GetFolderPath('UserProfile') }
    if ($PSVersionTable.PSEdition -ne 'Core' -and (Get-RuntimeEngine) -like '*pwsh.exe') {
        exit (Start-RuntimeProcess $PSCommandPath $options)
    }
    if (-not $selected) {
        if ([Console]::IsInputRedirected) { throw 'Supply -Components when input is redirected.' }
        $options = Read-InstallerSelection (Resolve-RuntimeOption $options)
        if ($options.Cancelled) { exit 2 }
        $options.Remove('Cancelled')
        $options.InteractiveSession = $true
    }
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    try { $admin = (New-Object Security.Principal.WindowsPrincipal($identity)).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator) }
    finally { $identity.Dispose() }
    if (-not $admin) { exit (Start-RuntimeProcess $PSCommandPath $options -Elevated) }
    exit (Complete-InstallerRun (Invoke-RuntimePlan $options) $options)
} catch { Write-InstallerStatus Failed $_.Exception.Message; exit 1 }

#Requires -Version 5.1
param([switch]$KeepDownloads, [Alias('h','Help')][switch]$ShowHelp)
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$dir = $null
try {
    if ($ShowHelp -or $args -contains '--help') {
        '-Components -ExcludeComponents -DotNetChannels -VisualCppVersions -KeepDownloads -ReportPath'
        exit 0
    }
    $curl = @(Get-Command "$env:SystemRoot/System32/curl.exe",curl.exe -Type Application -EA Ignore)[0]
    $flags = '-fsSL --max-redirs 0 --proto =https --tlsv1.2 --retry 4 --connect-timeout 30 -m120 --fail-early' -split ' '
    $repo = 'slyfox1186/msft-visual-c-and-directx-offline-installer'
    [string]$sha = & $curl @flags -H Accept:application/vnd.github.sha "https://api.github.com/repos/$repo/commits/heads/main"
    if ($LASTEXITCODE -or $sha -cnotmatch '\A[a-f0-9]{40}\z') { throw 'Invalid revision.' }
    $dir = (New-Item (Join-Path ([IO.Path]::GetTempPath()) ('msft-runtime-launcher-' + [guid]::NewGuid().ToString('N'))) -ItemType Directory).FullName
    & $curl @flags --create-dirs -o "$dir/#1" "https://raw.githubusercontent.com/$repo/$sha/{Install.ps1,src/RuntimeInstaller.psm1,src/ConsoleUI.psm1,config/packages.psd1}"
    if ($LASTEXITCODE) { throw 'Source download failed.' }
    foreach ($file in Get-ChildItem -LiteralPath $dir -Recurse -Force) {
        if ((!$file.PSIsContainer -and !$file.Length) -or ($file.Attributes -band 'ReparsePoint')) { throw 'Invalid source.' }
        if (!$file.PSIsContainer) { $null = [scriptblock]::Create([IO.File]::ReadAllText($file.FullName)) }
    }
    Import-Module "$dir/src/RuntimeInstaller.psm1" -Force
    exit (Start-RuntimeProcess "$dir/Install.ps1" (@{ SourceRevision = $sha } + $PSBoundParameters) $args -NewWindow:([Console]::IsInputRedirected))
} finally {
    if ($dir) {
        if (Get-Item -LiteralPath $dir -Force | Where-Object { $_.Name -cnotmatch '\Amsft-runtime-launcher-[a-f0-9]{32}\z' -or ($_.Attributes -band 'ReparsePoint') }) { throw 'Unsafe cleanup.' }
        Remove-Item -LiteralPath $dir -Recurse -Force
    }
}

# Blank line submits -Command -.

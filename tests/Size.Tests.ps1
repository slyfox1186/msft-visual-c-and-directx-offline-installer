#Requires -Version 5.1
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$baseline = @{
    'Install.ps1' = @(287, 14404)
    'Start.ps1' = @(179, 10434)
    'src/RuntimeInstaller.psm1' = @(1782, 72146)
    'src/ConsoleUI.psm1' = @(613, 34668)
}
foreach ($file in $baseline.Keys) {
    $path = Join-Path (Split-Path $PSScriptRoot -Parent) $file
    $lines = [IO.File]::ReadAllLines($path).Count
    $bytes = (Get-Item -LiteralPath $path).Length
    if ($lines -gt [math]::Floor($baseline[$file][0] * 0.2) -or $bytes -gt [math]::Floor($baseline[$file][1] * 0.2)) {
        throw "$file exceeds the 80% reduction budget: $lines lines, $bytes bytes."
    }
}
Write-Output 'All four files meet the 80% line and byte reduction budgets.'

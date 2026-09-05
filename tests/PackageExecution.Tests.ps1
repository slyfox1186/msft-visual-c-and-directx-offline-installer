#Requires -Version 5.1
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
Import-Module "$PSScriptRoot/../src/RuntimeInstaller.psm1" -Force
$module = Get-Module RuntimeInstaller
$owned = Join-Path ([IO.Path]::GetTempPath()) ('msft-runtime-installer-' + [guid]::NewGuid().ToString('N'))
$workspace = Join-Path $owned 'fixtures [01]'
$null = New-Item $workspace -ItemType Directory
$script:checks = 0
function Assert-True([bool]$Condition, [string]$Message) {
    $script:checks++
    if (-not $Condition) { throw $Message }
}
function Assert-Rejected([scriptblock]$Action) {
    $script:checks++
    try { & $Action } catch { return }
    throw 'Expected rejection.'
}
try {
    # Real PE version resources, real hashing, and real file cleanup. Only network,
    # Authenticode's OS trust provider, and process execution are simulated.
    $payload = Join-Path $owned 'payload.dll'
    $env:MSRI_TEST_PAYLOAD = $payload
    $compile = Join-Path $owned 'compile.ps1'
    [IO.File]::WriteAllText($compile, @'
$ErrorActionPreference = 'Stop'
Add-Type '[assembly:System.Reflection.AssemblyFileVersion("14.51.36247.0")] public class FixtureVersion {}' -OutputAssembly $env:MSRI_TEST_PAYLOAD
'@)
    # Core's Add-Type omits native PE resources; Windows reads those for file versions.
    if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) {
        & "$env:SystemRoot/System32/WindowsPowerShell/v1.0/powershell.exe" -NoProfile -ExecutionPolicy Bypass -File $compile
        if ($LASTEXITCODE -ne 0) { throw 'Fixture compilation failed.' }
    } else { & $compile }
    $version = [Diagnostics.FileVersionInfo]::GetVersionInfo($payload)
    Assert-True ((@($version.FileMajorPart,$version.FileMinorPart,$version.FileBuildPart,$version.FilePrivatePart) -join '.') -eq '14.51.36247.0') 'Fixture lacks the required file version.'
    $curl = Join-Path $workspace 'curl-fixture.ps1'
    [IO.File]::WriteAllText($curl, @'
$destination = $args[[array]::IndexOf($args, '--output') + 1]
if ($env:MSRI_TEST_DOCUMENT -eq 'oversized') {
    $stream = [IO.File]::Create($destination)
    try { $stream.SetLength(5MB + 1) } finally { $stream.Dispose() }
} elseif ($env:MSRI_TEST_DOCUMENT -eq 'invalid-utf8') {
    [IO.File]::WriteAllBytes($destination, [byte[]]@(255,255))
} else { Copy-Item -LiteralPath $env:MSRI_TEST_PAYLOAD -Destination $destination }
if ($env:MSRI_TEST_CURL_FAILURE -eq 'yes') { exit 22 }
$env:MSRI_TEST_EFFECTIVE_URI
exit 0
'@)
    & $module {
        param($Curl)
        $script:Curl = $Curl
        function script:Get-Command { [pscustomobject]@{ Source = $script:Curl } }
        function script:Test-Path {
            [CmdletBinding()]
            param($LiteralPath, $PathType)
            if ($LiteralPath -like '*System32*curl.exe') { return $false }
            Microsoft.PowerShell.Management\Test-Path @PSBoundParameters
        }
        function script:Get-AuthenticodeSignature {
            [CmdletBinding()]
            param($LiteralPath)
            if (-not (Microsoft.PowerShell.Management\Test-Path -LiteralPath $LiteralPath)) { throw 'Missing signature target.' }
            $subject = if ($LiteralPath -like '*DXSETUP.exe') { $script:SetupSigner } else { $script:Signer }
            [pscustomobject]@{ Status = $script:SignatureStatus; SignerCertificate = [pscustomobject]@{ Subject = $subject } }
        }
        function script:Start-Process {
            [CmdletBinding()]
            param($FilePath, $ArgumentList, [switch]$Wait, [switch]$PassThru)
            if (-not $Wait -or -not $PassThru) { throw 'Must wait and collect exit code.' }
            $script:Executions += @{ File = $FilePath; Arguments = $ArgumentList }
            if ($ArgumentList -contains '/Q') {
                $directory = ($ArgumentList | Where-Object { $_ -like '/T:*' }).Substring(4).TrimEnd('"')
                [IO.File]::WriteAllText((Join-Path $directory 'DXSETUP.exe'), 'extracted fixture')
                return [pscustomobject]@{ ExitCode = $script:ExtractorExit }
            }
            [pscustomobject]@{ ExitCode = $script:InstallerExit }
        }
        $script:SignatureStatus = 'Valid'
        $script:Signer = $script:SetupSigner = 'CN=Microsoft Corporation, O=Microsoft Corporation, C=US'
        $script:Executions = @()
        $script:InstallerExit = $script:ExtractorExit = 0
    } $curl
    $uri = $env:MSRI_TEST_EFFECTIVE_URI = 'https://download.microsoft.com/fixture.exe'
    $path = Join-Path $workspace 'fixture.exe'
    $env:MSRI_TEST_CURL_FAILURE = 'yes'
    Assert-Rejected { & $module { param($Uri,$Dir) Get-RemoteFile $Uri $Dir 'fixture.exe' } $uri $workspace }
    Assert-True (-not (Test-Path -LiteralPath $path)) 'Failed transfer retained.'
    $env:MSRI_TEST_CURL_FAILURE = 'no'
    foreach ($effective in @('http://download.microsoft.com/a.exe','https://evil.invalid/a.exe','https://user:pass@download.microsoft.com/a.exe','https://learn.microsoft.com/a.exe')) {
        $env:MSRI_TEST_EFFECTIVE_URI = $effective
        Assert-Rejected { & $module { param($Uri,$Dir) Get-RemoteFile $Uri $Dir 'fixture.exe' } $uri $workspace }
        Assert-True (-not (Test-Path -LiteralPath $path)) 'Untrusted redirect retained.'
    }
    $env:MSRI_TEST_EFFECTIVE_URI = $uri
    foreach ($mode in @('oversized','invalid-utf8')) {
        $env:MSRI_TEST_DOCUMENT = $mode
        Assert-Rejected { & $module { param($Uri,$Dir) Get-RemoteFile $Uri $Dir } $uri $workspace }
        Assert-True (@(Get-ChildItem -LiteralPath $workspace -Filter '*.txt').Count -eq 0) 'Rejected metadata retained.'
    }
    Remove-Item Env:MSRI_TEST_DOCUMENT
    [IO.File]::WriteAllText($path, 'existing file')
    Assert-Rejected { & $module { param($Uri,$Dir) Get-RemoteFile $Uri $Dir 'fixture.exe' } $uri $workspace }
    Assert-True ([IO.File]::ReadAllText($path) -eq 'existing file') 'Existing file overwritten or deleted.'
    Remove-Item -LiteralPath $path
    $catalog = Import-PowerShellDataFile "$PSScriptRoot/../config/packages.psd1"
    $package = @{ Kind = 'VisualCpp'; Name = 'vc-v14-x86.exe'; Uri = $uri; Hash = ''; Minimum = $catalog.VisualCpp.v14.MinimumVersion; Arguments = $catalog.VisualCpp.v14.Arguments }
    $path = Join-Path $workspace $package.Name
    $invoke = { & $module { param($Package,$Dir) Invoke-Package $Package $Dir } $package $workspace }
    $package.Minimum = '14.99.99999.0'
    Assert-Rejected $invoke
    Assert-True (-not (Test-Path -LiteralPath $path)) 'Version-floor rejection retained.'
    Assert-True ((& $module { $script:Executions.Count }) -eq 0) 'Rejected package executed.'
    $package.Minimum = '14.51.36247.0'
    foreach ($subject in @('O=Attacker','CN=Microsoft Corporation, O=Attacker','O=Microsoft Corporation Attacker')) {
        & $module { param($Subject) $script:Signer = $Subject } $subject
        Assert-Rejected $invoke
        Assert-True (-not (Test-Path -LiteralPath $path)) 'Wrong signer retained.'
    }
    & $module { $script:Signer = 'O=Microsoft Corporation'; $script:SignatureStatus = 'HashMismatch' }
    Assert-Rejected $invoke
    Assert-True (-not (Test-Path -LiteralPath $path)) 'Invalid signature retained.'
    & $module { $script:SignatureStatus = 'Valid' }
    foreach ($code in @(0,3010,1638,1641,1603)) {
        & $module { param($Code) $script:InstallerExit = $Code } $code
        if ($code -in @(0,3010,1638)) { Assert-True ((& $invoke) -eq ($code -eq 3010)) 'Incorrect VC result.' }
        else { Assert-Rejected $invoke }
        Remove-Item -LiteralPath $path -Force
    }
    $package = @{ Kind = 'DotNet'; Name = 'sdk.exe'; Uri = $uri; Hash = '0' * 128; Arguments = @('/install','/passive','/norestart') }
    $path = Join-Path $workspace $package.Name
    Assert-Rejected $invoke
    Assert-True (-not (Test-Path -LiteralPath $path)) 'SHA512 rejection retained.'
    $package.Hash = (Get-FileHash -LiteralPath $payload -Algorithm SHA512).Hash
    foreach ($code in @(0,3010,1638,1641)) {
        & $module { param($Code) $script:InstallerExit = $Code } $code
        if ($code -in @(0,3010)) { Assert-True ((& $invoke) -eq ($code -eq 3010)) 'Incorrect SDK result.' }
        else { Assert-Rejected $invoke }
        Remove-Item -LiteralPath $path -Force
    }
    $package = @{ Kind = 'DirectX'; Name = 'directx_Jun2010_redist.exe'; Uri = $uri; Hash = $catalog.DirectX.Sha256; Arguments = @('/silent') }
    $path = Join-Path $workspace $package.Name
    Assert-Rejected $invoke
    Assert-True (-not (Test-Path -LiteralPath $path)) 'SHA256 rejection retained.'
    $package.Hash = (Get-FileHash -LiteralPath $payload -Algorithm SHA256).Hash
    & $module { $script:InstallerExit = 0; $script:SetupSigner = 'O=Attacker' }
    Assert-Rejected $invoke
    Assert-True (-not (Test-Path -LiteralPath "$workspace/directx-extracted/DXSETUP.exe")) 'Untrusted extracted setup retained.'
    Remove-Item -LiteralPath $path, "$workspace/directx-extracted" -Recurse -Force
    & $module { $script:SetupSigner = 'O=Microsoft Corporation'; $script:InstallerExit = 3010 }
    Assert-True (& $invoke) 'DirectX restart lost.'
    $executions = @(& $module { $script:Executions })
    Assert-True ($executions[-1].Arguments[0] -eq '/silent') 'DirectX switch changed.'
    Assert-True ($executions[0].Arguments -contains '/norestart') 'VC restart suppression lost.'
} finally {
    Remove-Item Env:MSRI_TEST_PAYLOAD, Env:MSRI_TEST_CURL_FAILURE, Env:MSRI_TEST_EFFECTIVE_URI, Env:MSRI_TEST_DOCUMENT -ErrorAction SilentlyContinue
    Remove-RuntimeWorkspace $owned
    Import-Module "$PSScriptRoot/../src/RuntimeInstaller.psm1" -Force
}
Write-Output "Package execution checks passed: $script:checks (OS/network simulated)"

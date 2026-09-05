#Requires -Version 5.1
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
Import-Module "$PSScriptRoot/../src/RuntimeInstaller.psm1" -Force
$module = Get-Module RuntimeInstaller
$catalogPath = "$PSScriptRoot/../config/packages.psd1"
$catalog = Import-PowerShellDataFile -LiteralPath $catalogPath
$script:checks = 0
function Assert-Equal($Actual, $Expected) {
    $script:checks++
    if ([string]$Actual -cne [string]$Expected) { throw "Expected '$Expected', got '$Actual'." }
}
function Assert-Rejected([scriptblock]$Action) {
    $script:checks++
    try { $null = & $Action } catch { return }
    throw 'Expected rejection.'
}
Assert-Equal ((Resolve-RuntimeOption @{ Components = 'All'; ExcludeComponents = 'DirectX' }).Components -join ',') 'DotNet,VisualCpp'
Assert-Equal ((Resolve-RuntimeOption @{ Components = 'visualcpp,dotnet' }).Components -join ',') 'DotNet,VisualCpp'
foreach ($value in @('', 'All,DotNet', 'DotNet,dotnet', 'DotNet,', 'Unknown', "DotNet`nDirectX")) {
    Assert-Rejected { Resolve-RuntimeOption @{ Components = $value } }
}
Assert-Rejected { Resolve-RuntimeOption @{ Components = 'DotNet'; ExcludeComponents = 'DotNet' } }
Assert-Rejected { Resolve-RuntimeOption @{ ExcludeComponents = 'All' } }
Assert-Rejected { Resolve-RuntimeOption @{ Components = 'DirectX'; DotNetChannels = '8' } }
Assert-Rejected { Resolve-RuntimeOption @{ Components = 'DirectX'; VisualCppVersions = 'v14' } }
foreach ($component in @('DotNet','VisualCpp','DirectX','All')) {
    $options = Resolve-RuntimeOption @{ Components = $component }
    Assert-Equal ((Resolve-RuntimeOption $options).Components -join ',') ($options.Components -join ',')
}
Assert-Equal ((Resolve-RuntimeOption @{ DotNetChannels = '10, 8' }).DotNetChannels -join ',') '10.0,8.0'
foreach ($value in @('8,8.0','All,8','8.0-preview','../8.0','8.0,',"8.0`n9.0")) {
    Assert-Rejected { Resolve-RuntimeOption @{ DotNetChannels = $value } }
}
foreach ($value in @('2013,2013','All,v14','v15','../2008')) {
    Assert-Rejected { Resolve-RuntimeOption @{ VisualCppVersions = $value } }
}
foreach ($uri in @('http://download.microsoft.com/a.exe','https://download.microsoft.com.evil.invalid/a.exe',
    'https://user:secret@download.microsoft.com/a.exe','https://download.microsoft.com:444/a.exe','/a.exe',
    'https://learn.microsoft.com/a.exe','https://www.microsoft.com/a.exe','https://download.microsoft.com\evil/a.exe',
    "https://download.microsoft.com/a.exe`n",'https:/user:DEMO_PASSWORD@example.invalid/a?token=DEMO_TOKEN')) {
    Assert-Rejected { & $module { param($Uri) Assert-Uri $Uri } $uri }
}
foreach ($hostName in @('aka.ms','builds.dotnet.microsoft.com','download.microsoft.com','download.visualstudio.microsoft.com')) {
    Assert-Equal (& $module { param($HostName) (Assert-Uri "HTTPS://${HostName}:443/a?x=1#fragment").Host } $hostName) $hostName
}
try { & $module { Assert-Uri 'https:/user:DEMO_PASSWORD@example.invalid/a?token=DEMO_TOKEN' } } catch {
    Assert-Equal ($_.Exception.Message -match 'DEMO_PASSWORD|DEMO_TOKEN') $false
}

# Static sources remain real catalog data; only the Microsoft metadata transport is replaced.
& $module {
    function script:Get-RemoteFile {
        param($Uri, $Dir, $Name = '')
        $null = Assert-Uri $Uri
        if ($Dir -ne 'unused' -or $Name) { throw 'Unexpected fixture download.' }
        if ($Uri -like '*releases-index.json') { return ($script:Index | ConvertTo-Json -Depth 12) }
        if ($Uri -like '*latest.version') {
            if ($script:LatestFails) { throw 'Synthetic latest.version transfer failure.' }
            return $script:Latest
        }
        return ($script:Metadata | ConvertTo-Json -Depth 12)
    }
    $script:LatestFails = $false
}
$options = Resolve-RuntimeOption @{ Components = 'VisualCpp' }
foreach ($arch in @('x86','x64','arm64')) {
    $expected = if ($arch -eq 'x86') { 6 } else { 12 }
    $plan = @(Get-RuntimePlan $options 'unused' $arch $catalog)
    Assert-Equal $plan.Count $expected
    Assert-Equal @($plan.Name | Sort-Object -Unique).Count $expected
    Assert-Equal @($plan | Where-Object { $_.Name -like '*-arm64.exe' }).Count 0
    foreach ($family in @('2005','2008','2010','2012','2013','v14')) {
        Assert-Equal @($plan | Where-Object { $_.Name -eq "VisualCpp-$family-x86.exe" }).Count 1
        Assert-Equal @($plan | Where-Object { $_.Name -eq "VisualCpp-$family-x64.exe" }).Count ([int]($arch -ne 'x86'))
    }
    $filtered = Resolve-RuntimeOption @{ Components = 'VisualCpp'; VisualCppVersions = '2013,v14' }
    Assert-Equal @(Get-RuntimePlan $filtered 'unused' $arch $catalog).Count ($expected / 3)
}
Assert-Rejected { Get-RuntimePlan $options 'unused' arm $catalog }
Assert-Rejected { Get-RuntimePlan @{ Components = 'VisualCpp'; VisualCppVersions = '../2008' } 'unused' x64 $catalog }
foreach ($family in @('2005','2008','2010','2012','2013')) {
    foreach ($arch in @('x86','x64')) {
        $bad = Import-PowerShellDataFile -LiteralPath $catalogPath
        $bad.VisualCpp[$family].Sha256.Remove($arch)
        Assert-Rejected { Get-RuntimePlan $options 'unused' x64 $bad }
    }
}
foreach ($field in @('Uri','Sha256')) {
    foreach ($value in @('bad', "invalid`n", @('a','b'))) {
        $bad = Import-PowerShellDataFile -LiteralPath $catalogPath
        $bad.VisualCpp['2008'][$field]['x64'] = $value
        Assert-Rejected { Get-RuntimePlan $options 'unused' x64 $bad }
    }
    $bad = Import-PowerShellDataFile -LiteralPath $catalogPath
    $bad.VisualCpp['2008'][$field].Remove('x64')
    Assert-Rejected { Get-RuntimePlan $options 'unused' x64 $bad }
}
foreach ($value in @('', ('a' * 64 + "`n"), @(('a' * 64),('b' * 64)))) {
    $bad = Import-PowerShellDataFile -LiteralPath $catalogPath
    $bad.VisualCpp['2008'].Sha256.x86 = $value
    Assert-Rejected { Get-RuntimePlan $options 'unused' x64 $bad }
}
foreach ($value in @('', '14.0.12345.0', '14.51.36247.0-preview', "14.51.36247.0`n", @('14.51.36247.0','14.52.36247.0'))) {
    $bad = Import-PowerShellDataFile -LiteralPath $catalogPath
    $bad.VisualCpp.v14.MinimumVersion = $value
    Assert-Rejected { Get-RuntimePlan $options 'unused' x64 $bad }
}
$bad = Import-PowerShellDataFile -LiteralPath $catalogPath
$bad.VisualCpp.v14.Sha256 = 'a' * 64
Assert-Rejected { Get-RuntimePlan $options 'unused' x64 $bad }
$bad = Import-PowerShellDataFile -LiteralPath $catalogPath
$bad.VisualCpp['2008'].MinimumVersion = '14.51.36247.0'
Assert-Rejected { Get-RuntimePlan $options 'unused' x64 $bad }
$bad = Import-PowerShellDataFile -LiteralPath $catalogPath
$bad.VisualCpp.Remove('2010')
Assert-Rejected { Get-RuntimePlan $options 'unused' x64 $bad }
foreach ($value in @(@(), @(''), @('/install',42))) {
    $bad = Import-PowerShellDataFile -LiteralPath $catalogPath
    $bad.VisualCpp.v14.Arguments = $value
    Assert-Rejected { Get-RuntimePlan $options 'unused' x64 $bad }
}
$directX = Resolve-RuntimeOption @{ Components = 'DirectX' }
foreach ($arch in @('x86','x64','arm64')) {
    $plan = @(Get-RuntimePlan $directX 'unused' $arch $catalog)
    Assert-Equal $plan.Count 1
    Assert-Equal $plan[0].Name 'directx_Jun2010_redist.exe'
    Assert-Equal ($plan[0].Arguments -join ',') '/silent'
}
foreach ($entry in @(@('Uri','https://evil.invalid/a.exe'),@('Sha256','bad'))) {
    $bad = Import-PowerShellDataFile -LiteralPath $catalogPath
    $bad.DirectX[$entry[0]] = $entry[1]
    Assert-Rejected { Get-RuntimePlan $directX 'unused' x64 $bad }
}

function Get-SdkFixture([string]$Version) {
    $files = foreach ($arch in @('x86','x64','arm64')) {
        @{ rid = "win-$arch"; url = "https://builds.dotnet.microsoft.com/dotnet/Sdk/$Version/dotnet-sdk-$Version-win-$arch.exe"; hash = 'a' * 128 }
    }
    @{ version = $Version; files = @($files) }
}
$sdk = Get-SdkFixture '8.0.100'
$metadata = @{ 'latest-sdk' = '8.0.100'; 'channel-version' = '8.0'; releases = @(@{ sdks = @($sdk) }) }
$channel = @{ 'support-phase' = 'active'; 'release-type' = 'lts'; 'channel-version' = '8.0'; 'eol-date' = [datetime]::UtcNow.AddYears(1).ToString('yyyy-MM-dd'); 'releases.json' = 'https://builds.dotnet.microsoft.com/dotnet/releases.json' }
& $module {
    param($Metadata, $Channel)
    $script:Metadata = $Metadata
    $script:Index = @{ 'releases-index' = @($Channel) }
    $script:Latest = '8.0.100'
} $metadata $channel
$dotnet = Resolve-RuntimeOption @{ Components = 'DotNet'; DotNetChannels = '8' }
foreach ($arch in @('x86','x64','arm64')) {
    $plan = @(Get-RuntimePlan $dotnet 'unused' $arch $catalog)
    Assert-Equal $plan.Count 1
    Assert-Equal $plan[0].Name "dotnet-sdk-8.0.100-win-$arch.exe"
    Assert-Equal $plan[0].Hash ('a' * 128)
    $all = @(Get-RuntimePlan @{} 'unused' $arch $catalog)
    Assert-Equal $all.Count $(if ($arch -eq 'x86') { 8 } else { 14 })
    Assert-Equal ($all[0].Kind + ',' + $all[-1].Kind) 'DotNet,DirectX'
}
$sdkFile = $sdk.files[1]
$sdk.files = @($sdk.files[0],$sdk.files[2])
Assert-Rejected { Get-RuntimePlan $dotnet 'unused' x64 $catalog }
$sdk.files += $sdkFile
$metadata['channel-version'] = '9.0'
Assert-Rejected { Get-RuntimePlan $dotnet 'unused' x64 $catalog }
$metadata['channel-version'] = '8.0'
foreach ($hash in @(('a' * 127), ('a' * 128 + "`n"), @(('a' * 128),('b' * 128)))) {
    $sdkFile.hash = $hash
    Assert-Rejected { Get-RuntimePlan $dotnet 'unused' x64 $catalog }
}
$sdkFile.hash = 'a' * 128
$uri = $sdkFile.url
foreach ($value in @('https://evil.invalid/a.exe', $uri.Replace('8.0.100-win','8.0.200-win'), "$uri`n")) {
    $sdkFile.url = $value
    Assert-Rejected { Get-RuntimePlan $dotnet 'unused' x64 $catalog }
}
$sdkFile.url = $uri
$sdk.files += $sdkFile
Assert-Rejected { Get-RuntimePlan $dotnet 'unused' x64 $catalog }
$sdk.files = @($sdkFile)
$metadata.releases[0].sdks = @($sdk,$sdk)
Assert-Rejected { Get-RuntimePlan $dotnet 'unused' x64 $catalog }
$metadata.releases[0].sdks = @($sdk)
foreach ($entry in @(@('eol-date','2000-01-01'),@('eol-date','not-a-date'),@('support-phase','preview'),@('release-type','preview'))) {
    $old = $channel[$entry[0]]
    $channel[$entry[0]] = $entry[1]
    Assert-Rejected { Get-RuntimePlan $dotnet 'unused' x64 $catalog }
    $channel[$entry[0]] = $old
}
& $module { $script:Index['releases-index'] += $script:Index['releases-index'][0] }
Assert-Rejected { Get-RuntimePlan $dotnet 'unused' x64 $catalog }
& $module { $script:Index['releases-index'] = @($script:Index['releases-index'][0]) }
$channel['support-phase'] = 'maintenance'
$channel['release-type'] = 'sts'
& $module { $script:Latest = '8.0.999' }
Assert-Equal (Get-RuntimePlan $dotnet 'unused' x64 $catalog).Name 'dotnet-sdk-8.0.100-win-x64.exe'
& $module { $script:LatestFails = $true }
Assert-Equal (Get-RuntimePlan $dotnet 'unused' x64 $catalog).Name 'dotnet-sdk-8.0.100-win-x64.exe'
& $module { $script:LatestFails = $false }
$sdkNew = Get-SdkFixture '8.0.999'
$metadata.releases[0].sdks = @($sdk,$sdkNew)
$sdkNew.files[1].Remove('hash')
Assert-Equal (Get-RuntimePlan $dotnet 'unused' x64 $catalog).Name 'dotnet-sdk-8.0.100-win-x64.exe'
$sdkNew.files[1].hash = 'b' * 128
$sdkNew.files += @{ rid = 'win-x64'; url = 'https://builds.dotnet.microsoft.com/dotnet/Sdk/8.0.999/dotnet-sdk-8.0.999-win-x64.zip'; hash = 'c' * 128 }
Assert-Equal (Get-RuntimePlan $dotnet 'unused' x64 $catalog).Name 'dotnet-sdk-8.0.999-win-x64.exe'
& $module { $script:Latest = '9.0.100' }
$metadata['latest-sdk'] = '9.0.100'
$metadata.releases[0].sdks = @(Get-SdkFixture '9.0.100')
Assert-Rejected { Get-RuntimePlan $dotnet 'unused' x64 $catalog }
& $module { $script:Latest = '' }
$metadata['latest-sdk'] = @('8.0.100','8.0.999')
$metadata.releases[0].sdks = @($sdk,$sdkNew)
Assert-Rejected { Get-RuntimePlan @{ Components = 'DotNet,VisualCpp' } 'unused' x64 $catalog }

$workspace = Join-Path ([IO.Path]::GetTempPath()) ('msft-runtime-installer-' + [guid]::NewGuid().ToString('N'))
$null = New-Item $workspace -ItemType Directory
try {
    $link = Join-Path ([IO.Path]::GetTempPath()) ('msft-runtime-installer-' + [guid]::NewGuid().ToString('N'))
    $null = New-Item -ItemType SymbolicLink -Path $link -Target $workspace
    try {
        Assert-Rejected { Remove-RuntimeWorkspace $link }
        Assert-Equal (Test-Path $workspace) $true
    } finally { Remove-Item -LiteralPath $link -Force }
    foreach ($path in @([IO.Path]::GetTempPath(), (Join-Path $workspace 'child'), "$workspace-extra")) {
        Assert-Rejected { Remove-RuntimeWorkspace $path }
    }
    Remove-RuntimeWorkspace $workspace -WhatIf
    Assert-Equal (Test-Path $workspace) $true
} finally { Remove-RuntimeWorkspace $workspace }
Assert-Equal (Test-Path $workspace) $false
Import-Module "$PSScriptRoot/../src/RuntimeInstaller.psm1" -Force
$module = Get-Module RuntimeInstaller
& $module { function script:Get-CimInstance { $script:Cpu } }
foreach ($case in @(@(32,0,'x86'), @(32,9,'x86'), @(64,9,'x64'), @(64,12,'arm64'))) {
    & $module { param($Width,$Architecture) $script:Cpu = [pscustomobject]@{ AddressWidth = $Width; Architecture = $Architecture } } $case[0] $case[1]
    Assert-Equal (& $module { Get-Architecture }) $case[2]
}
& $module { $script:Cpu = [pscustomobject]@{ AddressWidth = 64; Architecture = 6 } }
Assert-Rejected { & $module { Get-Architecture } }
& $module { $script:Cpu = @() }
Assert-Rejected { & $module { Get-Architecture } }
& $module { $script:Cpu = @([pscustomobject]@{ AddressWidth = 64; Architecture = 9 },[pscustomobject]@{ AddressWidth = 64; Architecture = 12 }) }
Assert-Rejected { & $module { Get-Architecture } }
& $module {
    function script:Get-Architecture { 'x64' }
    function script:Get-RuntimePlan {
        @{ Name = 'First' }
        if ($script:PlanFails) { throw 'Synthetic planning failure after first candidate.' }
        @{ Name = 'Second' }
    }
    function script:Invoke-Package {
        $script:Executions++
        if ($script:PackageFails -and $script:Executions -eq 2) { throw 'Synthetic execution failure' }
        return $script:Restart
    }
    $script:PlanFails = $script:PackageFails = $script:Restart = $false
    $script:Executions = 0
}
$run = Invoke-RuntimePlan @{}
Assert-Equal $run.ExitCode 0
Assert-Equal $run.Completed 2
Assert-Equal $run.Planned 2
Assert-Equal ($run.Packages -join ',') 'First,Second'
Assert-Equal $run.Cleanup 'Removed'
& $module { $script:Restart = $true; $script:Executions = 0 }
$run = Invoke-RuntimePlan @{}
Assert-Equal $run.ExitCode 3010
Assert-Equal $run.RestartRequired $true
& $module { $script:PackageFails = $true; $script:Executions = 0 }
$run = Invoke-RuntimePlan @{}
Assert-Equal $run.ExitCode 1
Assert-Equal $run.Completed 1
Assert-Equal $run.Cleanup 'Removed'
& $module { $script:PlanFails = $true; $script:Executions = 0 }
$run = Invoke-RuntimePlan @{}
Assert-Equal $run.ExitCode 1
Assert-Equal (& $module { $script:Executions }) 0
Assert-Equal $run.Cleanup 'Removed'
$run = Invoke-RuntimePlan @{ KeepDownloads = $true }
Assert-Equal $run.ExitCode 1
Assert-Equal ($run.Cleanup -like 'Retained:*') $true
Remove-RuntimeWorkspace $run.Cleanup.Substring(10)
& $module {
    $script:PlanFails = $script:PackageFails = $script:Restart = $false
    $script:FailedCleanup = $null
    function script:Remove-RuntimeWorkspace { param($Path) $script:FailedCleanup = $Path; throw 'Synthetic cleanup failure.' }
}
$run = Invoke-RuntimePlan @{}
Assert-Equal $run.ExitCode 1
Assert-Equal $run.Cleanup 'Failed'
Assert-Equal ($run.Failure -like '*Synthetic cleanup failure*') $true
$failedCleanup = & $module { $script:FailedCleanup }
Import-Module "$PSScriptRoot/../src/RuntimeInstaller.psm1" -Force
Remove-RuntimeWorkspace $failedCleanup
Write-Output "Runtime checks passed: $script:checks"

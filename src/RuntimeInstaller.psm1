Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
Import-Module "$PSScriptRoot/ConsoleUI.psm1"
$script:families = '2005','2008','2010','2012','2013','v14'
$script:sdk = '\A\d{1,3}\.\d{1,2}\.\d{3}\z'
$script:channel = '\A\d{1,3}\.\d{1,2}\z'
$script:v14 = '\A14\.[1-9]\d{0,2}\.\d{1,5}\.\d{1,5}\z'
function Assert-Valid([bool]$Condition, [string]$Message) {
    if (-not $Condition) { throw $Message }
}
function Select-One([ValidateCount(1,1)][object[]]$Items) {
    $Items[0]
}
function Resolve-RuntimeOption([hashtable]$Options) {
    $result = $Options.Clone()
    $groups = 'DotNet','VisualCpp','DirectX'
    $rules = @{ Components = $groups -join '|'; ExcludeComponents = $groups -join '|'; VisualCppVersions = $script:families -join '|'; DotNetChannels = '\d{1,3}\.\d{1,2}' }
    foreach ($key in $rules.Keys) {
        $value = if ($result.ContainsKey($key)) { ($result[$key] -join ',').Trim() } elseif ($key -eq 'ExcludeComponents') { '' } else { 'All' }
        $tokens = @($value.Split(',').Trim())
        if ($key -eq 'ExcludeComponents' -and -not $value) { $tokens = @() }
        if ($key -eq 'DotNetChannels') { $tokens = @($tokens -replace '\A(\d{1,3})\z', '$1.0') }
        $pattern = '\A(?:All|(?:{0})(?:,(?:{0}))*)\z' -f $rules[$key]
        Assert-Valid (@($tokens | Group-Object).Count -eq $tokens.Count -and (($tokens -join ',') -match $pattern -or ($key -eq 'ExcludeComponents' -and -not $value))) "Invalid $key."
        $result[$key] = $tokens
    }
    if ($result.Components -contains 'All') { $result.Components = $groups }
    $result.Components = @($groups | Where-Object { $_ -in $result.Components -and $_ -notin $result.ExcludeComponents -and 'All' -notin $result.ExcludeComponents })
    Assert-Valid ($result.Components.Count -gt 0) 'Empty selection.'
    foreach ($pair in @(@('DotNet','DotNetChannels'), @('VisualCpp','VisualCppVersions'))) {
        Assert-Valid ($pair[0] -in $result.Components -or $result[$pair[1]][0] -eq 'All') "Disabled $($pair[0])."
    }
    $result.Remove('ExcludeComponents')
    $result
}
function Get-RuntimeEngine {
    @(Get-Command pwsh.exe,"$env:SystemRoot/System32/WindowsPowerShell/v1.0/powershell.exe" -CommandType Application -ErrorAction Ignore)[0].Source
}
function Start-RuntimeProcess {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param([string]$Path, [hashtable]$Options = @{}, [object[]]$ArgumentList = @(), [switch]$Elevated, [switch]$NewWindow)
    $tokens = @('-NoProfile','-ExecutionPolicy','Bypass','-File',$Path) + $ArgumentList
    foreach ($key in $Options.Keys) {
        if ($Options[$key] -is [bool] -or $Options[$key] -is [switch]) {
            if ($Options[$key]) { $tokens += "-$key" }
        } else { $tokens += @("-$key", ($Options[$key] -join ',')) }
    }
    $argv = foreach ($token in $tokens) {
        $value = $token -join ','
        Assert-Valid ($value -notmatch '[\x00-\x1f"]') 'Unsafe argument.'
        '"' + [regex]::Replace($value, '(\\+)\z', '$1$1') + '"'
    }
    $start = @{ FilePath = Get-RuntimeEngine; ArgumentList = $argv; Wait = $true; PassThru = $true }
    if ($Elevated) { $start.Verb = 'RunAs' }
    if ($Elevated -or $NewWindow) { $start.WindowStyle = 'Maximized' } else { $start.NoNewWindow = $true }
    if (-not $PSCmdlet.ShouldProcess($Path, 'Start installer')) { return 0 }
    $code = (Start-Process @start).ExitCode
    Assert-Valid ($code -in @(0,1,2,3010)) 'Unexpected child exit.'
    $code
}
function Get-Architecture {
    # WMI reports OS address width and native CPU even under process emulation.
    $cpu = Select-One @(Get-CimInstance Win32_Processor | Select-Object AddressWidth,Architecture -Unique)
    $arch = @{ '32/0'='x86'; '32/9'='x86'; '64/9'='x64'; '64/12'='arm64' }["$($cpu.AddressWidth)/$($cpu.Architecture)"]
    Assert-Valid ([bool]$arch) 'Unsupported architecture.'
    $arch
}
function Assert-Uri([string]$Uri) {
    $hosts = 'aka\.ms|(builds\.dotnet|download|download\.visualstudio)\.microsoft\.com'
    Assert-Valid ($Uri -match "\Ahttps://(?:$hosts)(?::443)?/[^\x00-\x20\\]*\z") 'Untrusted URI.'
    [uri]$Uri
}
function Get-RemoteFile([string]$Uri, [string]$Dir, [string]$Name = '') {
    $path = Join-Path $Dir $(if ($Name) { $Name } else { [guid]::NewGuid().ToString('N') + '.txt' })
    Assert-Valid (-not (Test-Path -LiteralPath $path)) 'Download already exists.'
    try {
        $null = Assert-Uri $Uri
        $curl = @(Get-Command "$env:SystemRoot\System32\curl.exe",curl.exe,curl -CommandType Application -ErrorAction Ignore)[0].Source
        $effective = (& $curl --fail --location --max-redirs 10 --proto '=https' --proto-redir '=https' --tlsv1.2 --retry 4 --retry-delay 2 --retry-connrefused --connect-timeout 30 --max-time 1800 --silent --show-error --output $path --write-out '%{url_effective}' --url $Uri | Out-String).Trim()
        Assert-Valid ($LASTEXITCODE -eq 0) "curl exit $LASTEXITCODE."
        $null = Assert-Uri $effective
        $file = Get-Item -LiteralPath $path -Force
        Assert-Valid (-not $file.PSIsContainer -and $file.Length -gt 0 -and -not ($file.Attributes -band 'ReparsePoint')) 'Invalid download.'
        if ($Name) { return $path }
        Assert-Valid ($file.Length -le 5MB) 'Metadata too large.'
        [IO.File]::ReadAllText($path, [Text.UTF8Encoding]::new($false, $true))
    } catch { Remove-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue; throw }
}
function ConvertTo-Package($Kind, $Name, $Uri, [string]$Hash, $Arguments, [string]$Minimum = '') {
    $null = Assert-Uri $Uri
    Assert-Valid (@($Arguments).Count -gt 0 -and -not @($Arguments | Where-Object { $_ -isnot [string] -or -not $_.Trim() }).Count) 'Invalid arguments.'
    $pattern = if ($Kind -eq 'DotNet') { '\A[a-f0-9]{128}\z' } else { '\A[a-f0-9]{64}\z' }
    if ($Minimum) { Assert-Valid ($Minimum -match $script:v14 -and -not $Hash) 'Invalid rolling policy.' }
    else { Assert-Valid ($Hash -match $pattern) 'Invalid package hash.' }
    $PSBoundParameters
}
function Get-SdkPlan($Options, $Dir, $Arch) {
    $base = 'https://builds.dotnet.microsoft.com/dotnet'
    $index = Get-RemoteFile "$base/release-metadata/releases-index.json" $Dir | ConvertFrom-Json
    $channels = @($index.'releases-index' | Where-Object {
        $_.'support-phase' -in @('active','maintenance') -and $_.'release-type' -in @('lts','sts') -and
        $_.'channel-version' -match $script:channel -and $_.'eol-date' -and
        [datetime]::ParseExact($_.'eol-date', 'yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture) -ge [datetime]::UtcNow.Date
    })
    Assert-Valid ($channels.Count -gt 0 -and @($channels | Group-Object channel-version).Count -eq $channels.Count) 'Missing or duplicate channels.'
    foreach ($wanted in $Options.DotNetChannels) { Assert-Valid ($wanted -eq 'All' -or $wanted -in $channels.'channel-version') 'Unsupported channel.' }
    foreach ($release in $channels) {
        $number = $release.'channel-version'
        if ('All' -notin $Options.DotNetChannels -and $number -notin $Options.DotNetChannels) { continue }
        $data = Get-RemoteFile $release.'releases.json' $Dir | ConvertFrom-Json
        Assert-Valid ($data.'channel-version' -eq $number) 'Channel mismatch.'
        try { $latest = (-split (Get-RemoteFile "$base/Sdk/$number/latest.version" $Dir))[-1] }
        catch { $latest = '' }
        $fallback = [string]$data.'latest-sdk'
        foreach ($version in @($latest, $fallback)) {
            try {
                Assert-Valid ($version -match $script:sdk -and $version.StartsWith("$number.")) 'Invalid SDK/channel.'
                $sdk = Select-One @($data.releases.sdks | Where-Object version -eq $version)
                $file = Select-One @($sdk.files | Where-Object { $_.rid -eq "win-$Arch" -and $_.url -match '\.exe\z' })
                $name = "dotnet-sdk-$version-win-$Arch.exe"
                Assert-Valid ([IO.Path]::GetFileName((Assert-Uri $file.url).AbsolutePath) -eq $name) 'SDK filename mismatch.'
                ConvertTo-Package DotNet $name $file.url $file.hash @('/install','/passive','/norestart')
                break
            } catch {
                if ($version -eq $fallback) { throw }
                Write-InstallerStatus Info 'latest.version lacks verified metadata; using releases.json.'
            }
        }
    }
}
function Get-RuntimePlan {
    param([hashtable]$Options, [string]$Dir, [ValidateSet('x86','x64','arm64')][string]$Arch, [hashtable]$Catalog)
    $Options = Resolve-RuntimeOption $Options
    if ('DotNet' -in $Options.Components) { Get-SdkPlan $Options $Dir $Arch }
    if ('VisualCpp' -in $Options.Components) {
        $versions = if ('All' -in $Options.VisualCppVersions) { $script:families } else { $Options.VisualCppVersions }
        foreach ($version in $versions) {
            $entry = $Catalog.VisualCpp[$version]
            Assert-Valid (($version -eq 'v14') -eq [bool]$entry['MinimumVersion']) 'Invalid version floor.'
            foreach ($cpu in 'x86','x64' | Where-Object { $_ -eq 'x86' -or $Arch -ne 'x86' }) {
                $hash = if ($version -eq 'v14') { $entry['Sha256'] } else { $entry.Sha256[$cpu] }
                ConvertTo-Package VisualCpp "VisualCpp-$version-$cpu.exe" ([string]$entry.Uri -f $cpu) $hash $entry.Arguments $entry['MinimumVersion']
            }
        }
    }
    if ('DirectX' -in $Options.Components) {
        ConvertTo-Package DirectX 'directx_Jun2010_redist.exe' $Catalog.DirectX.Uri $Catalog.DirectX.Sha256 @('/silent')
    }
}
function Assert-Signature($Path) {
    $signer = Get-AuthenticodeSignature -LiteralPath $Path
    Assert-Valid ($signer.Status -eq 'Valid' -and $signer.SignerCertificate -and $signer.SignerCertificate.Subject -match '(?:\A|,\s*)O=Microsoft Corporation(?:,|\z)') 'Invalid Microsoft signature.'
}
function Invoke-Package($p, $Dir) {
    Write-InstallerStatus Download $p.Name
    $path = Get-RemoteFile $p.Uri $Dir $p.Name
    try {
        if ($p.Hash) {
            $algorithm = if ($p.Hash.Length -eq 128) { 'SHA512' } else { 'SHA256' }
            Assert-Valid ((Get-FileHash -LiteralPath $path -Algorithm $algorithm).Hash -eq $p.Hash) 'Hash mismatch.'
        }
        if ($p.Kind -ne 'DotNet') { Assert-Signature $path }
        if ($p.Kind -eq 'VisualCpp') {
            $v = [Diagnostics.FileVersionInfo]::GetVersionInfo($path)
            $version = [version]::new($v.FileMajorPart,$v.FileMinorPart,$v.FileBuildPart,$v.FilePrivatePart)
            if ($p['Minimum']) { Assert-Valid ($version.ToString() -match $script:v14 -and $version -ge [version]$p['Minimum']) 'v14 below security floor.' }
            Write-InstallerStatus Verify "Signed version: $version"
        }
    } catch { Remove-Item -LiteralPath $path -Force; throw }
    if ($p.Kind -eq 'DirectX') {
        $folder = New-Item "$Dir/directx-extracted" -ItemType Directory
        Assert-Valid ((Start-Process $path -ArgumentList @('/Q', "/T:`"$($folder.FullName)`"") -Wait -PassThru).ExitCode -eq 0) 'Extraction failed.'
        $path = "$($folder.FullName)/DXSETUP.exe"
        try { Assert-Signature $path } catch { Remove-Item -LiteralPath $path -Force; throw }
    }
    Write-InstallerStatus Install $p.Name
    $code = (Start-Process $path -ArgumentList $p.Arguments -Wait -PassThru).ExitCode
    Assert-Valid ($code -in @(0,3010) -or ($p.Kind -eq 'VisualCpp' -and $code -eq 1638)) "Installer exit $code."
    Write-InstallerStatus OK "$($p.Name): exit $code"
    $code -eq 3010
}
function Remove-RuntimeWorkspace {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param($Path)
    $full = [IO.Path]::GetFullPath($Path).TrimEnd([char[]]'\/')
    $temp = [IO.Path]::GetTempPath().TrimEnd([char[]]'\/')
    Assert-Valid ((Split-Path $full -Parent) -ceq $temp -and (Split-Path $full -Leaf) -cmatch '\Amsft-runtime-(installer|launcher)-[a-f0-9]{32}\z') 'Unsafe workspace.'
    Assert-Valid (-not ((Get-Item -LiteralPath $full -Force).Attributes -band 'ReparsePoint')) 'Reparse-point workspace.'
    if ($PSCmdlet.ShouldProcess($full, 'Remove workspace')) { Remove-Item -LiteralPath $full -Recurse -Force }
}
function Invoke-RuntimePlan($Options) {
    $run = @{ ExitCode = 1; Completed = 0; Planned = 0; RestartRequired = $false; Cleanup = 'Not created'; Failure = ''; Started = [datetime]::Now; SourceRevision = $Options['SourceRevision'] }
    $dir = $null
    try {
        $run.Architecture = Get-Architecture
        $dir = New-Item (Join-Path ([IO.Path]::GetTempPath()) ('msft-runtime-installer-' + [guid]::NewGuid().ToString('N'))) -ItemType Directory
        $catalog = Import-PowerShellDataFile -LiteralPath "$PSScriptRoot/../config/packages.psd1"
        $plan = @(Get-RuntimePlan $Options $dir $run.Architecture $catalog)
        $run.Planned = $plan.Count
        $run.Packages = @($plan.Name)
        foreach ($package in $plan) {
            if (Invoke-Package $package $dir) { $run.RestartRequired = $true }
            $run.Completed++
        }
        $run.ExitCode = if ($run.RestartRequired) { 3010 } else { 0 }
    } catch { $run.Failure = $_.Exception.Message }
    finally {
        if ($dir) {
            try { $run.Cleanup = if ($Options['KeepDownloads']) { "Retained: $dir" } else { Remove-RuntimeWorkspace $dir; 'Removed' } }
            catch { $run.ExitCode = 1; $run.Cleanup = 'Failed'; $run.Failure += " Cleanup: $($_.Exception.Message)" }
        }
    }
    $run
}
Export-ModuleMember -Function Resolve-RuntimeOption, Get-RuntimeEngine, Start-RuntimeProcess, Get-RuntimePlan, Invoke-RuntimePlan, Remove-RuntimeWorkspace

#Requires -Version 5.1
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
Import-Module "$root/src/RuntimeInstaller.psm1" -Force
$engine = (Get-Process -Id $PID).Path
$temp = Join-Path ([IO.Path]::GetTempPath()) ('msri-launch-tests-' + [guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory $temp
$source = [IO.File]::ReadAllText("$root/Start.ps1")
$script:checks = 0
$script:failures = 0
function Assert-True([bool]$Condition, [string]$Message) {
    if (-not $Condition) { throw $Message }
}
function Invoke-Check([string]$Name, [scriptblock]$Action) {
    $script:checks++
    try { & $Action; Write-Host "PASS $Name" }
    catch { $script:failures++; Write-Host "FAIL ${Name}: $($_.Exception.Message)" }
}
function Invoke-TestScript([string]$Path, [string[]]$Arguments = @()) {
    # Windows PowerShell turns native stderr into error records; assertions inspect it below.
    $ErrorActionPreference = 'Continue'
    $text = & $engine -NoProfile -File $Path @Arguments 2>&1 | Out-String
    [pscustomobject]@{ ExitCode = $LASTEXITCODE; Text = $text }
}
$noNetwork = [regex]::Replace($source, '(?m)^\s*\$curl = .+$', "        throw 'Fixture curl failure'")
$mock = @'
function New-Item {
    param($Path, $ItemType)
    if ($env:MSRI_CASE -eq 'CreationFailure') {
        $null = [IO.Directory]::CreateDirectory($Path)
        [IO.File]::WriteAllText((Join-Path $Path 'keep.txt'), 'Unowned fixture')
        throw 'Directory creation failed.'
    }
    Microsoft.PowerShell.Management\New-Item -Path $Path -ItemType $ItemType
}
function Remove-Item {
    param($LiteralPath, [switch]$Recurse, [switch]$Force)
    if ($env:MSRI_CASE -eq 'CleanupFailure') { throw 'Cleanup failed.' }
    Microsoft.PowerShell.Management\Remove-Item -LiteralPath $LiteralPath -Recurse:$Recurse -Force:$Force
}
function Invoke-MockCurl {
    $native = @($args)
    [IO.File]::AppendAllText($env:MSRI_CALLS, ($native | ConvertTo-Json -Compress) + "`n")
    $global:LASTEXITCODE = 0
    $redirectIndex = [array]::IndexOf($native, '--max-redirs')
    if ($redirectIndex -lt 0 -or $native[$redirectIndex + 1] -ne '0' -or -not ($native -match '^-[^-]*L')) { throw 'Redirects must fail closed.' }
    foreach ($flag in @('--tlsv1.2', '--retry', '--connect-timeout', '--fail-early', '--proto', '=https')) {
        if ($native -notcontains $flag) { throw "Missing transport control: $flag" }
    }
    if ($native[-1] -like 'https://api.github.com/*') {
        if ($native[-1] -cne 'https://api.github.com/repos/slyfox1186/msft-visual-c-and-directx-offline-installer/commits/heads/main') { throw 'Wrong commit endpoint.' }
        if ($native -notcontains 'Accept:application/vnd.github.sha') { throw 'Expected the SHA media type.' }
        switch ($env:MSRI_CASE) {
            EmptySha { return '' }
            MultipleSha { return @(('a' * 40), ('b' * 40)) }
            BadSha { return ('A' * 40) }
            RefFailure { $global:LASTEXITCODE = 22 }
        }
        return ('a' * 40)
    }
    $expected = 'https://raw.githubusercontent.com/slyfox1186/msft-visual-c-and-directx-offline-installer/' + ('a' * 40) + '/{Install.ps1,src/RuntimeInstaller.psm1,src/ConsoleUI.psm1,config/packages.psd1}'
    if ($native[-1] -cne $expected -or $native -notcontains '--create-dirs') { throw 'Manifest is not pinned to the four fixed files.' }
    $output = $native[[array]::IndexOf($native, '-o') + 1]
    if ((Split-Path $output -Leaf) -ne '#1') { throw 'Glob output must preserve the fixed relative paths.' }
    $directory = Split-Path $output -Parent
    if ($env:MSRI_CASE -eq 'LinkedSourceDirectory') {
        $external = Join-Path $env:MSRI_LAUNCHER_TEMP 'external'
        $null = [IO.Directory]::CreateDirectory($external)
        $kind = if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) { 'Junction' } else { 'SymbolicLink' }
        $null = Microsoft.PowerShell.Management\New-Item -ItemType $kind -Path (Join-Path $directory 'src') -Target $external
    }
    foreach ($name in @('Install.ps1', 'src/RuntimeInstaller.psm1', 'src/ConsoleUI.psm1', 'config/packages.psd1')) {
        $path = Join-Path $directory $name
        $null = [IO.Directory]::CreateDirectory((Split-Path $path -Parent))
        $content = '# Valid fixture source'
        if ($name -eq 'src/RuntimeInstaller.psm1') {
            $content = @('function Start-RuntimeProcess {',
                'param($Path, $Options, $ArgumentList, [switch]$NewWindow)',
                '[IO.File]::WriteAllText($env:MSRI_CHILD, (@{Path=$Path;Options=$Options;Arguments=$ArgumentList;NewWindow=[bool]$NewWindow} | ConvertTo-Json -Depth 6))',
                'return 2', '}', 'Export-ModuleMember -Function Start-RuntimeProcess') -join "`n"
        }
        if ($name -eq 'Install.ps1' -and $env:MSRI_CASE -eq 'EmptySource') { $content = '' }
        if ($name -eq 'Install.ps1' -and $env:MSRI_CASE -eq 'BadSyntax') { $content = '{' }
        [IO.File]::WriteAllText($path, $content)
    }
    if ($env:MSRI_CASE -eq 'DownloadFailure') { $global:LASTEXITCODE = 22 }
    if ($env:MSRI_CASE -eq 'Redirect') { $global:LASTEXITCODE = 47 }
}
'@
try {
    Invoke-Check 'native stderr capture preserves failure output and status' {
        $path = Join-Path $temp 'stderr.ps1'
        [IO.File]::WriteAllText($path, '[Console]::Error.WriteLine("Expected stderr fixture"); exit 7')
        $result = Invoke-TestScript $path
        Assert-True ($result.ExitCode -eq 7 -and $result.Text -match 'Expected stderr fixture') 'Native failure was lost during capture.'
        Assert-True ($ErrorActionPreference -eq 'Stop') 'Capture changed the caller error policy.'
    }
    Invoke-Check 'all help entry points are offline' {
        $helpDirectory = Join-Path $temp 'help'
        $null = New-Item -ItemType Directory $helpDirectory
        [IO.File]::WriteAllText((Join-Path $helpDirectory 'Start.ps1'), $noNetwork)
        Copy-Item "$root/Bootstrap.ps1" $helpDirectory
        foreach ($name in @('Start.ps1', 'Bootstrap.ps1', 'Install.ps1')) {
            $path = if ($name -eq 'Install.ps1') { "$root/$name" } else { Join-Path $helpDirectory $name }
            foreach ($help in @('-Help', '--help')) {
                $result = Invoke-TestScript $path @($help)
                Assert-True ($result.ExitCode -eq 0 -and $result.Text -match 'Components' -and $result.Text -match 'ReportPath') "$name $help failed: $($result.Text)"
            }
        }
    }
    Invoke-Check 'legacy stdin actually executes and fails without network' {
        $process = New-Object Diagnostics.Process
        $process.StartInfo.FileName = $engine
        $process.StartInfo.Arguments = '-NoProfile -Command -'
        $process.StartInfo.UseShellExecute = $false
        $process.StartInfo.RedirectStandardInput = $true
        $process.StartInfo.RedirectStandardOutput = $true
        $process.StartInfo.RedirectStandardError = $true
        try {
            $null = $process.Start()
            $process.StandardInput.Write($noNetwork)
            $process.StandardInput.Close()
            $text = $process.StandardOutput.ReadToEnd() + $process.StandardError.ReadToEnd()
            $process.WaitForExit()
            Assert-True ($process.ExitCode -eq 1 -and $text -match 'Fixture curl failure') 'Legacy stdin skipped execution.'
        } finally { $process.Dispose() }
    }
    Invoke-Check 'Install rejects malformed selection and unknown arguments before platform or network work' {
        foreach ($invalid in @(
            @{ Arguments = @('-Components', ''); Error = 'Invalid Components|MissingArgument' },
            @{ Arguments = @('-Components', 'DotNet,dotnet'); Error = 'Duplicate Components' },
            @{ Arguments = @('-Components', 'VisualCpp', '-DotNetChannels', '8.0'); Error = 'Disabled DotNet' },
            @{ Arguments = @('-Unknown', 'value'); Error = 'Unknown argument' })) {
            $result = Invoke-TestScript "$root/Install.ps1" $invalid.Arguments
            Assert-True ($result.ExitCode -eq 1 -and $result.Text -match $invalid.Error) "Validation did not run first: $($result.Text)"
        }
    }
    Invoke-Check 'cleanup rejects non-GUID directories and directory links' {
        $tree = [Management.Automation.Language.Parser]::ParseInput($source, [ref]$null, [ref]$null)
        $finally = $tree.Find({ param($node) $node -is [Management.Automation.Language.TryStatementAst] -and $null -ne $node.Finally }, $true).Finally.Extent.Text
        $cleanup = [scriptblock]::Create($finally.Substring(1, $finally.Length - 2))
        $dir = Join-Path $temp 'unowned'
        $null = New-Item -ItemType Directory $dir
        $marker = Join-Path $dir 'keep.txt'
        [IO.File]::WriteAllText($marker, 'keep me')
        $rejected = $false
        try { & $cleanup } catch { $rejected = $true }
        Assert-True ($rejected -and (Test-Path $marker)) 'Unowned directory was removed.'
        $dir = Join-Path $temp 'guard[01]/unowned'
        $null = [IO.Directory]::CreateDirectory($dir)
        $marker = Join-Path $dir 'keep.txt'
        [IO.File]::WriteAllText($marker, 'keep me')
        $rejected = $false
        try { & $cleanup } catch { $rejected = $true }
        Assert-True ($rejected -and (Test-Path -LiteralPath $marker)) 'Bracket path bypassed cleanup ownership checks.'
        $target = Join-Path $temp 'unowned'
        $marker = Join-Path $target 'keep.txt'
        $dir = Join-Path $temp ('msft-runtime-launcher-' + [guid]::NewGuid().ToString('N'))
        $kind = if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) { 'Junction' } else { 'SymbolicLink' }
        $null = New-Item -ItemType $kind -Path $dir -Target $target
        $rejected = $false
        try { & $cleanup } catch { $rejected = $true }
        Assert-True ($rejected -and (Test-Path -LiteralPath $marker)) 'Linked directory was removed.'
    }
    Invoke-Check 'native forwarding preserves raw arrays, paths, bound switches, and child status' {
        $fixture = Join-Path $temp 'argument fixture.ps1'
        $env:MSRI_ARGUMENTS = Join-Path $temp 'arguments.json'
        [IO.File]::WriteAllText($fixture, @'
param([string[]]$Components, $DotNetChannels, $ReportPath, [switch]$KeepDownloads, $SourceRevision)
$options = @{} + $PSBoundParameters
$options.KeepDownloads = [bool]$KeepDownloads
[IO.File]::WriteAllText($env:MSRI_ARGUMENTS, ($options | ConvertTo-Json))
exit 2
'@)
        & (Get-Module RuntimeInstaller) { param($path) $script:FixtureEngine = $path; function script:Get-RuntimeEngine { $script:FixtureEngine } } $engine
        $path = 'C:\space and $dollar;literal\'
        $raw = @('-Components', @('DotNet', 'VisualCpp'), '-DotNetChannels', '8.0,10.0', '-ReportPath', $path)
        foreach ($keep in @($false, $true)) {
            $code = Start-RuntimeProcess $fixture @{ SourceRevision = ('a' * 40); KeepDownloads = [switch]$keep } -ArgumentList $raw
            $received = [IO.File]::ReadAllText($env:MSRI_ARGUMENTS) | ConvertFrom-Json
            Assert-True ($code -eq 2 -and ($received.Components -join ',') -eq 'DotNet,VisualCpp') 'List or exit code changed.'
            Assert-True ($received.ReportPath -ceq $path -and $received.KeepDownloads -eq $keep) 'Path or bound switch changed.'
        }
        $rejected = $false
        try { $null = Start-RuntimeProcess $fixture @{} -ArgumentList @('-ReportPath', 'unsafe"argument') }
        catch { $rejected = $true }
        Assert-True $rejected 'Unsafe native argument was accepted.'
    }
    foreach ($case in @('Success', 'LiteralTemp[01]', 'BadSyntax[01]', 'EmptySha', 'MultipleSha', 'BadSha', 'RefFailure', 'CreationFailure', 'DownloadFailure', 'EmptySource', 'BadSyntax', 'Redirect', 'LinkedSourceDirectory', 'CleanupFailure')) {
        Invoke-Check "immutable source and cleanup: $case" {
            $directory = Join-Path $temp $case
            $null = New-Item -ItemType Directory $directory
            $env:MSRI_CASE = if ($case -eq 'BadSyntax[01]') { 'BadSyntax' } else { $case }
            $env:MSRI_CALLS = Join-Path $directory 'calls.jsonl'
            $env:MSRI_CHILD = Join-Path $directory 'child.json'
            $env:MSRI_LAUNCHER_TEMP = $directory
            $launcher = [regex]::Replace($source, '(?m)^\s*\$curl = .+$', '        $curl = "Invoke-MockCurl"')
            $launcher = $launcher.Replace('[IO.Path]::GetTempPath()', '$env:MSRI_LAUNCHER_TEMP')
            $file = Join-Path $directory 'fixture.ps1'
            [IO.File]::WriteAllText($file, $mock + "`n& {`n" + $launcher + "`n} -Components DotNet,VisualCpp -ReportPath 'C:\report path\' -KeepDownloads`n")
            $result = Invoke-TestScript $file
            $successful = $case -in @('Success', 'LiteralTemp[01]')
            $expected = if ($successful) { 2 } else { 1 }
            Assert-True ($result.ExitCode -eq $expected) "Unexpected exit for ${case}: $($result.Text)"
            $retained = if ($case -in @('CreationFailure', 'CleanupFailure')) { 1 } else { 0 }
            Assert-True (@(Get-ChildItem -LiteralPath $directory -Directory -Filter 'msft-runtime-launcher-*').Count -eq $retained) 'Unexpected workspace ownership/cleanup result.'
            Assert-True ((Test-Path -LiteralPath $env:MSRI_CHILD) -eq ($successful -or $case -eq 'CleanupFailure')) 'Unvalidated source executed.'
            if ($case -eq 'CreationFailure') { Assert-True (@(Get-ChildItem $directory -Recurse -Filter keep.txt).Count -eq 1) 'Unowned files were removed.' }
            if ($successful) {
                $child = [IO.File]::ReadAllText($env:MSRI_CHILD) | ConvertFrom-Json
                Assert-True ($child.Options.SourceRevision -ceq ('a' * 40) -and $child.Options.KeepDownloads.IsPresent) 'Validated revision or switch was lost.'
                Assert-True ($child.NewWindow -and @($child.Arguments).Count -gt 0) 'Redirected console or raw arguments were lost.'
            }
        }
    }
} finally {
    foreach ($name in @('MSRI_ARGUMENTS','MSRI_CASE','MSRI_CALLS','MSRI_CHILD','MSRI_LAUNCHER_TEMP')) { Remove-Item "Env:$name" -ErrorAction SilentlyContinue }
    Remove-Item -LiteralPath $temp -Recurse -Force
}
Write-Host "Launcher: $script:checks checks, $script:failures failures"
if ($script:failures) { exit 1 }

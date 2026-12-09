#!/usr/bin/env pwsh
<#
 Copyright 2026 Han Li and contributors

 Licensed under the Apache License, Version 2.0 (the "License");
 you may not use this file except in compliance with the License.
 You may obtain a copy of the License at

     http://www.apache.org/licenses/LICENSE-2.0

 Unless required by applicable law or agreed to in writing, software
 distributed under the License is distributed on an "AS IS" BASIS,
 WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 See the License for the specific language governing permissions and
 limitations under the License.
#>
<#
.SYNOPSIS
Benchmarks vfox against the pinned mise and proto on Windows (bench.sh does the
same on Linux and macOS; asdf has no Windows build).

.DESCRIPTION
The competitors and hyperfine come from the versions and SHA-256 checksums in
versions.env. Every tool gets the same stub runtime (./stub) in two versions,
installed from local files, so no download is timed. hyperfine does not take
turns between commands, so each case runs several short rounds, and the order
of the tools rotates by one each round. report.py builds the table from the
individual runs in the exported JSON files.

.EXAMPLE
pwsh scripts/bench/bench.ps1 -VfoxPr .\vfox-pr.exe -VfoxMain .\vfox-main.exe -Rounds 10
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$VfoxPr,
    [string]$VfoxMain = '',
    [int]$Rounds = 10,
    [string]$Work = '',
    [string]$Out = ''
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

$BenchDir = $PSScriptRoot
$Pins = @{}
foreach ($line in Get-Content -LiteralPath (Join-Path $BenchDir 'versions.env')) {
    if ($line -match '^\s*#' -or $line -match '^\s*$') { continue }
    $k, $v = $line -split '=', 2
    $Pins[$k.Trim()] = $v.Trim()
}

$VfoxPr = (Resolve-Path -LiteralPath $VfoxPr).Path
if ($VfoxMain) { $VfoxMain = (Resolve-Path -LiteralPath $VfoxMain).Path }

$arch = switch ([System.Runtime.InteropServices.RuntimeInformation]::OSArchitecture.ToString()) {
    'X64' { 'x64' }
    'Arm64' { 'arm64' }
    default { throw "unsupported architecture: $_" }
}
$Key = if ($arch -eq 'x64') { 'WINDOWS_X64' } else { 'WINDOWS_ARM64' }

if (-not $Work) { $Work = Join-Path ([System.IO.Path]::GetTempPath()) ("vfox-bench-" + [guid]::NewGuid().ToString('N')) }
New-Item -ItemType Directory -Force -Path $Work | Out-Null
$Work = (Resolve-Path -LiteralPath $Work).Path
$ToolsDir = Join-Path $Work 'tools'
$Results = Join-Path $Work 'results'
New-Item -ItemType Directory -Force -Path $ToolsDir, $Results, (Join-Path $Work 'downloads') | Out-Null
Get-ChildItem -Path $Results -Filter *.json -ErrorAction SilentlyContinue | Remove-Item -Force

function Get-Archive([string]$Name, [string]$Url, [string]$Sha, [string]$Dest) {
    $archive = Join-Path (Join-Path $Work 'downloads') ([System.IO.Path]::GetFileName(([uri]$Url).AbsolutePath))
    if (-not (Test-Path -LiteralPath $archive)) {
        Invoke-WebRequest -Uri $Url -OutFile $archive
    }
    $actual = (Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($actual -ne $Sha.ToLowerInvariant()) {
        throw "checksum mismatch for $archive`: got $actual, want $Sha"
    }
    New-Item -ItemType Directory -Force -Path $Dest | Out-Null
    if ($archive.EndsWith('.zip')) {
        Expand-Archive -LiteralPath $archive -DestinationPath $Dest -Force
    }
    elseif ($archive.EndsWith('.tar.xz') -or $archive.EndsWith('.tar.gz')) {
        & tar -xf $archive -C $Dest
        if ($LASTEXITCODE -ne 0) { throw "tar failed for $archive" }
    }
    Write-Host "installed $Name from $([System.IO.Path]::GetFileName($archive))"
}

$miseAsset = "mise-$($Pins['MISE_VERSION'])-windows-$arch.zip"
Get-Archive "mise $($Pins['MISE_VERSION'])" "https://github.com/jdx/mise/releases/download/$($Pins['MISE_VERSION'])/$miseAsset" $Pins["MISE_SHA256_$Key"] (Join-Path $ToolsDir 'mise')
$protoTarget = if ($arch -eq 'x64') { 'x86_64-pc-windows-msvc' } else { 'aarch64-pc-windows-msvc' }
Get-Archive "proto $($Pins['PROTO_VERSION'])" "https://github.com/moonrepo/proto/releases/download/$($Pins['PROTO_VERSION'])/proto_cli-$protoTarget.zip" $Pins["PROTO_SHA256_$Key"] (Join-Path $ToolsDir 'proto')
$hfTarget = if ($arch -eq 'x64') { 'x86_64-pc-windows-msvc' } else { 'aarch64-pc-windows-msvc' }
Get-Archive "hyperfine $($Pins['HYPERFINE_VERSION'])" "https://github.com/sharkdp/hyperfine/releases/download/$($Pins['HYPERFINE_VERSION'])/hyperfine-$($Pins['HYPERFINE_VERSION'])-$hfTarget.zip" $Pins["HYPERFINE_SHA256_$Key"] (Join-Path $ToolsDir 'hyperfine')

function Find-Exe([string]$Dir, [string]$Name) {
    $found = Get-ChildItem -Path $Dir -Recurse -File -Filter $Name | Select-Object -First 1
    if (-not $found) { throw "$Name not found under $Dir" }
    return $found.FullName
}
$Mise = Find-Exe (Join-Path $ToolsDir 'mise') 'mise.exe'
$Proto = Find-Exe (Join-Path $ToolsDir 'proto') 'proto.exe'
$Hyperfine = Find-Exe (Join-Path $ToolsDir 'hyperfine') 'hyperfine.exe'
$Pwsh = (Get-Process -Id $PID).Path

# The stub runtime, built for this machine in both versions.
$StubBin = Join-Path $Work 'stub-bin'
$Archives = Join-Path $Work 'stub-archives'
$StubRoot = Join-Path $Work 'stub-root'
foreach ($v in '1.0.0', '1.1.0') {
    New-Item -ItemType Directory -Force -Path $StubBin, $Archives, (Join-Path $StubRoot "$v/bin") | Out-Null
    Push-Location (Join-Path $BenchDir 'stub')
    try {
        & go build -trimpath -ldflags "-s -w -X main.version=$v" -o (Join-Path $StubBin "stub-$v.exe") .
        if ($LASTEXITCODE -ne 0) { throw "building the stub failed" }
    }
    finally { Pop-Location }
    Copy-Item -LiteralPath (Join-Path $StubBin "stub-$v.exe") -Destination (Join-Path $StubRoot "$v/bin/stub.exe")
    & tar -czf (Join-Path $Archives "stub-$v.tar.gz") -C (Join-Path $StubRoot $v) .
    if ($LASTEXITCODE -ne 0) { throw "packing the stub archive failed" }
}

# A local HTTP server serves the stub archives to proto, whose plugin downloads
# over HTTP only.
$listener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, 0)
$listener.Start()
$Port = $listener.LocalEndpoint.Port
$listener.Stop()
$Python = (Get-Command python3 -ErrorAction SilentlyContinue) ?? (Get-Command python -ErrorAction SilentlyContinue)
if (-not $Python) { throw 'python3 or python is required for the local stub archive server and report.py' }
$Http = Start-Process -FilePath $Python.Source -ArgumentList @('-m', 'http.server', "$Port", '--bind', '127.0.0.1', '--directory', $Archives) -PassThru

try {
    $Tools = @('vfox-pr')
    if ($VfoxMain) { $Tools += 'vfox-main' }
    $Tools += @('mise', 'proto')

    function Get-ToolHome([string]$Tool) { Join-Path $Work "home-$Tool" }
    function Get-Project([string]$Tool) { Join-Path $Work "project-$Tool" }
    function Get-VfoxBin([string]$Tool) { if ($Tool -eq 'vfox-main') { $VfoxMain } else { $VfoxPr } }

    # Runs a command with a clean environment that holds only one tool's home.
    function Invoke-Clean([string]$Tool, [string[]]$Command, [string]$Dir = '') {
        $home_ = Get-ToolHome $Tool
        if (-not $Dir) {
            $Dir = Get-Project $Tool
            if (-not (Test-Path -LiteralPath $Dir)) { $Dir = $Work }
        }
        $sysRoot = $env:SystemRoot
        $cleanPath = "$sysRoot\System32;$sysRoot;$sysRoot\System32\WindowsPowerShell\v1.0"
        $psi = [System.Diagnostics.ProcessStartInfo]::new()
        $psi.FileName = $Command[0]
        for ($i = 1; $i -lt $Command.Length; $i++) { $psi.ArgumentList.Add($Command[$i]) }
        # Read stderr while stdout is read, so neither pipe fills up and blocks.
        $psi.WorkingDirectory = $Dir
        $psi.UseShellExecute = $false
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $psi.Environment.Clear()
        $vars = @{
            SystemRoot = $sysRoot; PATH = $cleanPath; HOME = $home_; USERPROFILE = $home_
            SystemDrive = $env:SystemDrive; ComSpec = $env:ComSpec; PATHEXT = $env:PATHEXT
            TEMP = $env:TEMP; TMP = $env:TMP
            VFOX_HOME = $home_; PROTO_HOME = $home_
            MISE_DATA_DIR = $home_; MISE_CONFIG_DIR = (Join-Path $home_ 'config'); MISE_CACHE_DIR = (Join-Path $home_ 'cache'); MISE_STATE_DIR = (Join-Path $home_ 'state')
            BENCH_STUB_BIN = $StubBin
        }
        foreach ($k in $vars.Keys) { if ($null -ne $vars[$k]) { $psi.Environment[$k] = $vars[$k] } }
        $p = [System.Diagnostics.Process]::Start($psi)
        $stderrTask = $p.StandardError.ReadToEndAsync()
        $stdout = $p.StandardOutput.ReadToEnd()
        $stderr = $stderrTask.GetAwaiter().GetResult()
        $p.WaitForExit()
        return [pscustomobject]@{ ExitCode = $p.ExitCode; Out = $stdout; Err = $stderr }
    }

    function Clear-BenchDir([string]$Path) {
        if (Test-Path -LiteralPath $Path) { Remove-Item -LiteralPath $Path -Recurse -Force }
        New-Item -ItemType Directory -Force -Path $Path | Out-Null
    }

    function Initialize-Vfox([string]$Tool) {
        $home_ = Get-ToolHome $Tool
        Clear-BenchDir $home_
        $zip = Join-Path $Work "$Tool-stub-plugin.zip"
        if (Test-Path -LiteralPath $zip) { Remove-Item -LiteralPath $zip -Force }
        Compress-Archive -Path (Join-Path $BenchDir 'plugins/vfox-stub/*') -DestinationPath $zip
        $vfox = Get-VfoxBin $Tool
        $r = Invoke-Clean $Tool @($vfox, 'add', 'stub', '--source', $zip) $Work
        if ($r.ExitCode -ne 0) { throw "vfox add failed: $($r.Err)" }
        foreach ($v in '1.0.0', '1.1.0') {
            $r = Invoke-Clean $Tool @($vfox, 'link', "stub@$v", (Join-Path $StubRoot $v)) $Work
            if ($r.ExitCode -ne 0) { throw "vfox link failed: $($r.Err) $($r.Out)" }
        }
        $project = Get-Project $Tool
        Clear-BenchDir $project
        $r = Invoke-Clean $Tool @($Pwsh, '-NoLogo', '-NoProfile', '-Command', "& { Invoke-Expression (& '$vfox' activate pwsh | Out-String); & '$vfox' use -p stub@1.0.0 }")
        if ($r.ExitCode -ne 0) { throw "vfox use failed: $($r.Err) $($r.Out)" }
    }

    # mise runs asdf plugin scripts with bash, which a Windows machine may not
    # have, so mise installs the stub through its http backend from the local
    # HTTP server instead.
    function Initialize-Mise {
        Clear-BenchDir (Get-ToolHome 'mise')
        $project = Get-Project 'mise'
        Clear-BenchDir $project
        @"
[tools]
"http:stub" = { version = "1.0.0", url = "http://127.0.0.1:$Port/stub-{{ version }}.tar.gz", bin_path = "bin" }
"@ | Set-Content -LiteralPath (Join-Path $project 'mise.toml')
        foreach ($v in '1.0.0', '1.1.0') {
            $r = Invoke-Clean 'mise' @($Mise, 'install', "http:stub@$v")
            if ($r.ExitCode -ne 0) { throw "mise install failed: $($r.Err)" }
        }
        $r = Invoke-Clean 'mise' @($Mise, 'use', 'http:stub@1.0.0')
        if ($r.ExitCode -ne 0) { throw "mise use failed: $($r.Err)" }
    }

    function Initialize-Proto {
        Clear-BenchDir (Get-ToolHome 'proto')
        $plugin = Join-Path $Work 'proto-stub.toml'
        (Get-Content -LiteralPath (Join-Path $BenchDir 'plugins/proto-stub/stub.toml') -Raw).Replace('@BENCH_STUB_URL@', "http://127.0.0.1:$Port") | Set-Content -LiteralPath $plugin -NoNewline
        $project = Get-Project 'proto'
        Clear-BenchDir $project
        $pluginUrl = 'file:///' + ($plugin -replace '\\', '/')
        @"
stub = "1.0.0"

[plugins.tools]
stub = "$pluginUrl"
"@ | Set-Content -LiteralPath (Join-Path $project '.prototools')
        $null = Invoke-Clean 'proto' @($Proto, 'trust', '.')
        foreach ($v in '1.0.0', '1.1.0') {
            $r = Invoke-Clean 'proto' @($Proto, 'install', 'stub', $v)
            if ($r.ExitCode -ne 0) { throw "proto install failed: $($r.Err)" }
        }
    }

    # One PowerShell script per case and tool, run by hyperfine through pwsh -File.
    function Write-CaseScript([string]$Tool) {
        $dir = Join-Path $Work "cases/$Tool"
        New-Item -ItemType Directory -Force -Path $dir | Out-Null
        $home_ = Get-ToolHome $Tool
        $project = Get-Project $Tool
        $binDir = Join-Path $Work "bin-$Tool"
        $sysRoot = $env:SystemRoot
        $prelude = @"
`$ErrorActionPreference = 'Stop'
Set-Location -LiteralPath '$project'
`$env:USERPROFILE = '$home_'; `$env:HOME = '$home_'
`$env:PATH = '$binDir;$sysRoot\System32;$sysRoot'
`$env:VFOX_HOME = '$home_'; `$env:PROTO_HOME = '$home_'
`$env:MISE_DATA_DIR = '$home_'; `$env:MISE_CONFIG_DIR = '$home_\config'; `$env:MISE_CACHE_DIR = '$home_\cache'; `$env:MISE_STATE_DIR = '$home_\state'
function Assert-Stub([string]`$out) { if (`$out.Trim() -ne 'stub 1.0.0') { [Console]::Error.WriteLine("unexpected stub output: `$out"); exit 1 } }
"@
        $rcFile = Join-Path $Work "profile-$Tool.ps1"
        $scripts = @{}
        switch -Regex ($Tool) {
            '^vfox-' {
                $vfox = Get-VfoxBin $Tool
                (Invoke-Clean $Tool @($vfox, 'activate', 'pwsh')).Out | Set-Content -LiteralPath $rcFile
                $scripts['hook'] = "& '$vfox' env -s pwsh | Out-Null"
                $scripts['runtime'] = "Invoke-Expression (& '$vfox' activate pwsh | Out-String)`nAssert-Stub (& stub | Out-String)"
                $scripts['exec'] = "Assert-Stub (& '$vfox' exec stub -- stub | Out-String)"
                $scripts['current'] = "& '$vfox' current stub | Out-Null"
                # `vfox use` needs the shell hook, so load the activation first.
                $scripts['switch'] = ". '$rcFile'`n& '$vfox' use -p stub@1.1.0 | Out-Null"
                $scripts['switch-prepare'] = ". '$rcFile'`n& '$vfox' use -p stub@1.0.0 | Out-Null"
            }
            '^mise$' {
                (Invoke-Clean 'mise' @($Mise, 'activate', 'pwsh')).Out | Set-Content -LiteralPath $rcFile
                $scripts['hook'] = "& '$Mise' hook-env -s pwsh | Out-Null"
                $scripts['runtime'] = "Invoke-Expression (& '$Mise' activate pwsh | Out-String)`nAssert-Stub (& stub | Out-String)"
                $scripts['exec'] = "Assert-Stub (& '$Mise' exec -- stub | Out-String)"
                $scripts['current'] = "& '$Mise' current http:stub | Out-Null"
                $scripts['switch'] = "& '$Mise' use http:stub@1.1.0 *> `$null"
                $scripts['switch-prepare'] = "& '$Mise' use http:stub@1.0.0 *> `$null"
            }
            '^proto$' {
                $act = (Invoke-Clean 'proto' @($Proto, 'activate', 'powershell')).Out
                ($act -split "`n" | Where-Object { $_ -notmatch '^\{"type"' }) -join "`n" | Set-Content -LiteralPath $rcFile
                $scripts['hook'] = "& '$Proto' activate powershell --export *> `$null"
                $scripts['runtime'] = "`$env:PATH = '$home_\shims;' + `$env:PATH`nAssert-Stub (& stub | Out-String)"
                $scripts['exec'] = "Assert-Stub (& '$Proto' run stub -- stub 2>`$null | Out-String)"
                $scripts['current'] = "& '$Proto' status *> `$null"
                $scripts['switch'] = "& '$Proto' pin stub 1.1.0 *> `$null"
                $scripts['switch-prepare'] = "& '$Proto' pin stub 1.0.0 *> `$null"
            }
        }
        # Starting PowerShell with a profile that activates the tool.
        $scripts['shell'] = "& '$Pwsh' -NoLogo -Command `". '$rcFile'`" *> `$null"
        foreach ($name in $scripts.Keys) {
            Set-Content -LiteralPath (Join-Path $dir "$name.ps1") -Value ($prelude + "`n" + $scripts[$name] + "`n")
        }
    }

    foreach ($tool in $Tools) {
        switch -Regex ($tool) {
            '^vfox-' { Initialize-Vfox $tool }
            '^mise$' { Initialize-Mise }
            '^proto$' { Initialize-Proto }
        }
        $binDir = Join-Path $Work "bin-$tool"
        New-Item -ItemType Directory -Force -Path $binDir | Out-Null
        switch -Regex ($tool) {
            '^vfox-' { Copy-Item -LiteralPath (Get-VfoxBin $tool) -Destination (Join-Path $binDir 'vfox.exe') -Force }
            '^mise$' { Copy-Item -LiteralPath $Mise -Destination (Join-Path $binDir 'mise.exe') -Force }
            '^proto$' { Copy-Item -LiteralPath $Proto -Destination (Join-Path $binDir 'proto.exe') -Force }
        }
        Write-CaseScript $tool
    }

    $Cases = @('hook', 'runtime', 'exec', 'current', 'switch', 'shell')

    function Invoke-CaseScript([string]$Case, [string]$Tool) {
        $script = Join-Path $Work "cases/$Tool/$Case.ps1"
        if (-not (Test-Path -LiteralPath $script)) { return $true }
        & $Pwsh -NoLogo -NoProfile -File $script *> $null
        return ($LASTEXITCODE -eq 0)
    }

    foreach ($c in $Cases) {
        foreach ($tool in $Tools) {
            if (-not (Invoke-CaseScript $c $tool)) {
                & $Pwsh -NoLogo -NoProfile -File (Join-Path $Work "cases/$tool/$c.ps1")
                throw "setup check failed: $c for $tool"
            }
        }
    }
    # The switch check leaves every project on 1.1.0; put them back on 1.0.0.
    foreach ($tool in $Tools) { $null = Invoke-CaseScript 'switch-prepare' $tool }

    # Rotated rounds: in round r, the tool at index i runs at position (i + r) mod n.
    $n = $Tools.Count
    foreach ($c in $Cases) {
        for ($r = 0; $r -lt $Rounds; $r++) {
            for ($i = 0; $i -lt $n; $i++) {
                $tool = $Tools[($i + $r) % $n]
                $script = Join-Path $Work "cases/$tool/$c.ps1"
                if (-not (Test-Path -LiteralPath $script)) { continue }
                $hfArgs = @('--runs', '1', '--warmup', '0', '--style', 'none')
                if ($c -eq 'switch') {
                    $prep = Join-Path $Work "cases/$tool/switch-prepare.ps1"
                    $hfArgs += @('--prepare', "`"$Pwsh`" -NoLogo -NoProfile -File `"$prep`"")
                }
                $hfArgs += @('--export-json', (Join-Path $Results "${c}__${tool}__r${r}.json"))
                $hfArgs += "`"$Pwsh`" -NoLogo -NoProfile -File `"$script`""
                & $Hyperfine @hfArgs *> $null
                if ($LASTEXITCODE -ne 0) { throw "hyperfine failed for $c / $tool" }
            }
        }
    }

    $meta = @(
        '--meta', "runner: Windows $arch",
        '--meta', "vfox (PR): $((& $VfoxPr --version) | Select-Object -First 1)",
        '--meta', "mise $($Pins['MISE_VERSION']), proto $($Pins['PROTO_VERSION'])",
        '--meta', 'stub runtime 1.0.0 and 1.1.0, built from scripts/bench/stub',
        '--meta', "rounds: $Rounds, one run per tool per round, tool order rotated each round"
    )
    if ($VfoxMain) { $meta += @('--meta', "vfox (main): $((& $VfoxMain --version) | Select-Object -First 1)") }
    $table = & $Python.Source (Join-Path $BenchDir 'report.py') $Results --title "Benchmark on windows $arch" @meta
    if ($Out) { $table | Set-Content -LiteralPath $Out } else { $table | Write-Output }
    if ($env:GITHUB_STEP_SUMMARY) { $table | Add-Content -LiteralPath $env:GITHUB_STEP_SUMMARY }
}
finally {
    if ($Http -and -not $Http.HasExited) { Stop-Process -Id $Http.Id -Force }
}

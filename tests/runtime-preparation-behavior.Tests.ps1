$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent $PSScriptRoot
$runtimeScript = Join-Path $repoRoot 'run-dsh.ps1'
$testRoot = Join-Path $env:TEMP ('dsh-runtime-tests-' + [guid]::NewGuid().ToString('N'))
$profileRoot = Join-Path $testRoot 'profile'
$runtimeRoot = Join-Path $profileRoot 'dsh-launch\runtime'
$fakeBin = Join-Path $testRoot 'fake-bin'
$npmLog = Join-Path $testRoot 'npm.log'
$nodeLog = Join-Path $testRoot 'node.log'
$peerScanLog = Join-Path $testRoot 'peer-scan.log'
$runtimeHarness = Join-Path $testRoot 'invoke-runtime-with-scan-log.ps1'
$script:Passed = 0

function Assert-Equal {
    param($Expected, $Actual, [string]$Message)
    if ($Expected -ne $Actual) { throw "$Message (expected: $Expected, actual: $Actual)" }
}

function Assert-True {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw $Message }
}

function Assert-Match {
    param([string]$Actual, [string]$Pattern, [string]$Message)
    if ($Actual -notmatch $Pattern) { throw "$Message`nActual:`n$Actual" }
}

function Assert-NotMatch {
    param([string]$Actual, [string]$Pattern, [string]$Message)
    if ($Actual -match $Pattern) { throw "$Message`nActual:`n$Actual" }
}

function Invoke-Test {
    param([string]$Name, [scriptblock]$Body)
    & $Body
    $script:Passed++
    Write-Host "PASS: $Name"
}

function Invoke-Runtime {
    param(
        [string]$SelectedRuntimeRoot = $runtimeRoot,
        [string]$PeerMode = '',
        [switch]$TrackPeerScans,
        [switch]$NoOpen,
        [switch]$PrepareOnly,
        [string]$NodeVersion = ''
    )

    $previousPath = $env:PATH
    $previousNpmLog = $env:DSH_TEST_NPM_LOG
    $previousNodeLog = $env:DSH_TEST_NODE_LOG
    $previousUserProfile = $env:USERPROFILE
    $previousPeerMode = $env:DSH_TEST_PEER_MODE
    $previousPeerScanLog = $env:DSH_TEST_PEER_SCAN_LOG
    $previousNodeVersion = $env:DSH_TEST_NODE_VERSION
    $previousErrorActionPreference = $ErrorActionPreference
    try {
        $env:PATH = "$fakeBin;$previousPath"
        $env:DSH_TEST_NPM_LOG = $npmLog
        $env:DSH_TEST_NODE_LOG = $nodeLog
        $env:USERPROFILE = $profileRoot
        $env:DSH_TEST_PEER_MODE = $PeerMode
        $env:DSH_TEST_PEER_SCAN_LOG = $peerScanLog
        $env:DSH_TEST_NODE_VERSION = $NodeVersion
        $ErrorActionPreference = 'Continue'
        $scriptPath = if ($TrackPeerScans) { $runtimeHarness } else { $runtimeScript }
        $scriptArguments = if ($TrackPeerScans) {
            @('-RuntimeScript', $runtimeScript, '-Version', '0.1.0-rc.8', '-RuntimeRoot', $SelectedRuntimeRoot, '-DshArguments', 'web')
        } else {
            @('-Version', '0.1.0-rc.8', '-RuntimeRoot', $SelectedRuntimeRoot, '-DshArguments', 'web')
        }
        if ($NoOpen) { $scriptArguments += '-NoOpen' }
        if ($PrepareOnly) { $scriptArguments += '-PrepareOnly' }
        $output = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $scriptPath @scriptArguments 2>&1
        return [pscustomobject]@{
            ExitCode = $LASTEXITCODE
            Output = [string]($output -join [Environment]::NewLine)
        }
    } finally {
        $env:PATH = $previousPath
        $env:DSH_TEST_NPM_LOG = $previousNpmLog
        $env:DSH_TEST_NODE_LOG = $previousNodeLog
        $env:USERPROFILE = $previousUserProfile
        $env:DSH_TEST_PEER_MODE = $previousPeerMode
        $env:DSH_TEST_PEER_SCAN_LOG = $previousPeerScanLog
        $env:DSH_TEST_NODE_VERSION = $previousNodeVersion
        $ErrorActionPreference = $previousErrorActionPreference
    }
}

function Invoke-UnsafeRuntime {
    param([string]$UnsafeRoot)

    $previousPath = $env:PATH
    $previousNpmLog = $env:DSH_TEST_NPM_LOG
    $previousNodeLog = $env:DSH_TEST_NODE_LOG
    $previousUserProfile = $env:USERPROFILE
    try {
        $env:PATH = "$fakeBin;$previousPath"
        $env:DSH_TEST_NPM_LOG = $npmLog
        $env:DSH_TEST_NODE_LOG = $nodeLog
        $env:USERPROFILE = $profileRoot
        $previousErrorPreference = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        $output = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $runtimeScript `
            -Version '0.1.0-rc.8' -RuntimeRoot $UnsafeRoot -DshArguments 'web' 2>&1
        $exitCode = $LASTEXITCODE
        $ErrorActionPreference = $previousErrorPreference
        return [pscustomobject]@{
            ExitCode = $exitCode
            Output = [string]($output -join [Environment]::NewLine)
        }
    } finally {
        $env:PATH = $previousPath
        $env:DSH_TEST_NPM_LOG = $previousNpmLog
        $env:DSH_TEST_NODE_LOG = $previousNodeLog
        $env:USERPROFILE = $previousUserProfile
    }
}

function New-FakeReadyRuntime {
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [Parameter(Mandatory = $true)][string]$DshVersion
    )

    $dshRoot = Join-Path (Join-Path (Join-Path $Root 'node_modules') '@deepseek-ai') 'dsh'
    New-Item -ItemType Directory -Force -Path (Join-Path $dshRoot 'lib') | Out-Null
    $fakeEntry = "#!/usr/bin/env node`r`n" + (('// fake dsh entrypoint`r`n') * 80)
    [IO.File]::WriteAllText((Join-Path $dshRoot 'lib\bin.js'), $fakeEntry, [Text.Encoding]::ASCII)
    [IO.File]::WriteAllText(
        (Join-Path $dshRoot 'package.json'),
        (@{ name = '@deepseek-ai/dsh'; version = $DshVersion } | ConvertTo-Json),
        [Text.UTF8Encoding]::new($false)
    )
    [IO.File]::WriteAllText(
        (Join-Path $Root 'dsh-runtime-ready.json'),
        (@{ SchemaVersion = 2; Version = $DshVersion; ValidatedBy = 'npm-ls-all' } | ConvertTo-Json),
        [Text.UTF8Encoding]::new($false)
    )
}

New-Item -ItemType Directory -Force -Path $testRoot, $fakeBin | Out-Null
try {
    $runtimeHarnessScript = @'
param(
    [Parameter(Mandatory = $true)][string]$RuntimeScript,
    [Parameter(Mandatory = $true)][string]$Version,
    [Parameter(Mandatory = $true)][string]$RuntimeRoot,
    [string[]]$DshArguments = @('web')
)

function global:Get-ChildItem {
    [IO.File]::AppendAllText($env:DSH_TEST_PEER_SCAN_LOG, "scan`r`n")
    Microsoft.PowerShell.Management\Get-ChildItem @args
}

& $RuntimeScript -Version $Version -RuntimeRoot $RuntimeRoot -DshArguments $DshArguments
exit $LASTEXITCODE
'@
    [IO.File]::WriteAllText($runtimeHarness, $runtimeHarnessScript, [Text.UTF8Encoding]::new($false))

    $fakeNpmScript = @'
param([Parameter(ValueFromRemainingArguments = $true)][string[]]$NpmArguments)
$ErrorActionPreference = 'Stop'
[IO.File]::AppendAllText($env:DSH_TEST_NPM_LOG, ($NpmArguments -join ' ') + [Environment]::NewLine)
if ($env:DSH_TEST_PEER_MODE -eq 'install-fails' -and $NpmArguments[0] -eq 'install') {
    [Console]::Error.WriteLine('npm error simulated install failure')
    exit 1
}
$prefixIndex = [Array]::IndexOf($NpmArguments, '--prefix')
    $runtimeRoot = $NpmArguments[$prefixIndex + 1]
    $modules = Join-Path $runtimeRoot 'node_modules\@deepseek-ai'
    $argumentText = $NpmArguments -join ' '

    if ($NpmArguments[0] -eq 'ls') {
        $repairMarker = Join-Path $runtimeRoot 'react-peer-repaired.txt'
        if ($env:DSH_TEST_PEER_MODE -eq 'incompatible-react' -and -not (Test-Path -LiteralPath $repairMarker)) {
            [Console]::Error.WriteLine('npm error code ELSPROBLEMS')
            Write-Output '{"name":"runtime","problems":["invalid: react@19.2.8 node_modules/react"]}'
            exit 1
        }
        $otelRepairMarker = Join-Path $runtimeRoot 'otel-peer-repaired.txt'
        if ($env:DSH_TEST_PEER_MODE -eq 'incompatible-otel' -and -not (Test-Path -LiteralPath $otelRepairMarker)) {
            [Console]::Error.WriteLine('npm error code ELSPROBLEMS')
            Write-Output '{"name":"runtime","problems":["invalid: @opentelemetry/api@1.10.0 node_modules/@opentelemetry/api"]}'
            exit 1
        }
        if ($env:DSH_TEST_PEER_MODE -eq 'unknown-audit-error') {
            [Console]::Error.WriteLine('npm error code ELSPROBLEMS')
            Write-Output '{"name":"runtime","problems":["missing: unknown-package@1.0.0"]}'
            exit 1
        }
        Write-Output '{"name":"runtime","problems":[]}'
        exit 0
    }

    if ($argumentText -match '@deepseek-ai/dsh@0\.1\.0-rc\.8') {
    $dshRoot = Join-Path $modules 'dsh'
    $bootRoot = Join-Path $modules 'dsh-app-boot'
    New-Item -ItemType Directory -Force -Path (Join-Path $dshRoot 'lib'), $bootRoot | Out-Null
    [IO.File]::WriteAllText((Join-Path $dshRoot 'lib\bin.js'), ('#!/usr/bin/env node' + (';' * 2048)), [Text.Encoding]::ASCII)
    [IO.File]::WriteAllText(
        (Join-Path $dshRoot 'package.json'),
        (@{ name = '@deepseek-ai/dsh'; version = '0.1.0-rc.8' } | ConvertTo-Json),
        [Text.UTF8Encoding]::new($false)
    )
        [IO.File]::WriteAllText(
            (Join-Path $bootRoot 'package.json'),
        (@{
            name = '@deepseek-ai/dsh-app-boot'
            version = '0.1.0-rc.8'
            peerDependencies = @{
                '@deepseek-ai/cordis-plugin-group' = '^1.0.1'
                '@deepseek-ai/optional-monitor' = '^1.0.0'
            }
            peerDependenciesMeta = @{
                '@deepseek-ai/optional-monitor' = @{ optional = $true }
            }
        } | ConvertTo-Json -Depth 5),
            [Text.UTF8Encoding]::new($false)
        )
        if ($env:DSH_TEST_PEER_MODE -eq 'incompatible-react') {
            $reactRoot = Join-Path $runtimeRoot 'node_modules\react'
            $reactDomRoot = Join-Path $runtimeRoot 'node_modules\react-dom'
            New-Item -ItemType Directory -Force -Path $reactRoot, $reactDomRoot | Out-Null
            [IO.File]::WriteAllText((Join-Path $reactRoot 'package.json'), '{"name":"react","version":"19.2.8"}', [Text.Encoding]::ASCII)
            [IO.File]::WriteAllText((Join-Path $reactDomRoot 'package.json'), '{"name":"react-dom","version":"19.2.8"}', [Text.Encoding]::ASCII)
        }
        if ($env:DSH_TEST_PEER_MODE -eq 'incompatible-otel') {
            $otelRoot = Join-Path $runtimeRoot 'node_modules\@opentelemetry\api'
            New-Item -ItemType Directory -Force -Path $otelRoot | Out-Null
            [IO.File]::WriteAllText((Join-Path $otelRoot 'package.json'), '{"name":"@opentelemetry/api","version":"1.10.0"}', [Text.Encoding]::ASCII)
        }
    }

    if ($argumentText -match '@deepseek-ai/cordis-plugin-group@') {
    $peerRoot = Join-Path $modules 'cordis-plugin-group'
    New-Item -ItemType Directory -Force -Path $peerRoot | Out-Null
    [IO.File]::WriteAllText(
        (Join-Path $peerRoot 'package.json'),
        (@{ name = '@deepseek-ai/cordis-plugin-group'; version = '1.0.1' } | ConvertTo-Json),
        [Text.UTF8Encoding]::new($false)
    )
    }


    if ($argumentText -match 'react@18\.3\.1' -and $argumentText -match 'react-dom@18\.3\.1') {
        $reactRoot = Join-Path $runtimeRoot 'node_modules\react'
        $reactDomRoot = Join-Path $runtimeRoot 'node_modules\react-dom'
        New-Item -ItemType Directory -Force -Path $reactRoot, $reactDomRoot | Out-Null
        [IO.File]::WriteAllText((Join-Path $reactRoot 'package.json'), '{"name":"react","version":"18.3.1"}', [Text.Encoding]::ASCII)
        [IO.File]::WriteAllText((Join-Path $reactDomRoot 'package.json'), '{"name":"react-dom","version":"18.3.1"}', [Text.Encoding]::ASCII)
        Set-Content -LiteralPath (Join-Path $runtimeRoot 'react-peer-repaired.txt') -Value 'ok' -Encoding ASCII
    }

    if ($argumentText -match '@opentelemetry/api@1\.9\.1') {
        $otelRoot = Join-Path $runtimeRoot 'node_modules\@opentelemetry\api'
        New-Item -ItemType Directory -Force -Path $otelRoot | Out-Null
        [IO.File]::WriteAllText((Join-Path $otelRoot 'package.json'), '{"name":"@opentelemetry/api","version":"1.9.1"}', [Text.Encoding]::ASCII)
        Set-Content -LiteralPath (Join-Path $runtimeRoot 'otel-peer-repaired.txt') -Value 'ok' -Encoding ASCII
    }
    exit 0
'@
    [IO.File]::WriteAllText((Join-Path $fakeBin 'fake-npm.ps1'), $fakeNpmScript, [Text.UTF8Encoding]::new($false))
    [IO.File]::WriteAllText(
        (Join-Path $fakeBin 'npm.cmd'),
        "@echo off`r`npowershell.exe -NoProfile -ExecutionPolicy Bypass -File `"%~dp0fake-npm.ps1`" %*`r`nexit /b %ERRORLEVEL%`r`n",
        [Text.Encoding]::ASCII
    )
    [IO.File]::WriteAllText(
        (Join-Path $fakeBin 'node.cmd'),
        "@echo off`r`nif not `"%1`"==`"--version`" echo %*>>`"%DSH_TEST_NODE_LOG%`"`r`nif defined DSH_TEST_NODE_VERSION if `"%DSH_TEST_NODE_VERSION%`"==`"NONE`" exit /b 0`r`nif defined DSH_TEST_NODE_VERSION echo %DSH_TEST_NODE_VERSION%`r`nif not defined DSH_TEST_NODE_VERSION echo v22.19.0`r`nif defined DSH_TEST_NODE_DELAY powershell.exe -NoProfile -Command `"Start-Sleep -Seconds %DSH_TEST_NODE_DELAY%`"`r`nexit /b 0`r`n",
        [Text.Encoding]::ASCII
    )

    Invoke-Test 'installs the DSH runtime, completes required peers, and reuses a ready version' {
        [IO.File]::WriteAllText($peerScanLog, '', [Text.Encoding]::ASCII)
        $first = Invoke-Runtime -TrackPeerScans
        Assert-Equal 0 $first.ExitCode "Runtime preparation should succeed. Output:`n$($first.Output)"
        Assert-Match $first.Output 'Validating DSH runtime dependencies\.\.\.' 'Runtime preparation should announce dependency validation'
        Assert-Match $first.Output 'Starting DeepSeek Harness web service\.\.\.' 'Runtime preparation should announce Web service startup'
        Assert-Equal 2 @([IO.File]::ReadAllLines($peerScanLog)).Count 'One peer-install round should require two dependency scans'
        $npmCalls = [IO.File]::ReadAllText($npmLog)
        $nodeCalls = [IO.File]::ReadAllText($nodeLog)
        Assert-Match $npmCalls '(?m)^install .*--legacy-peer-deps .*@deepseek-ai/dsh@0\.1\.0-rc\.8' 'The primary runtime tree should use the proven npm resolution mode'
        Assert-Match $npmCalls '@deepseek-ai/cordis-plugin-group@(?:\^)?1\.0\.1' 'A missing required peer should be installed explicitly'
        Assert-NotMatch $npmCalls '@deepseek-ai/optional-monitor@' 'An optional peer must not be installed automatically'
        Assert-Match $nodeCalls '@deepseek-ai\\dsh\\lib\\bin\.js web' 'The prepared DSH entrypoint should receive the requested argument'
        $ready = Get-Content -LiteralPath (Join-Path $runtimeRoot 'dsh-runtime-ready.json') -Raw | ConvertFrom-Json
        Assert-Equal 2 $ready.SchemaVersion 'The ready marker must record the dependency-validation schema'
        Assert-Equal 'npm-ls-all' $ready.ValidatedBy 'The ready marker must identify the complete npm dependency audit'

        $callsBeforeReuse = @([IO.File]::ReadAllLines($npmLog)).Count
        $scansBeforeReuse = @([IO.File]::ReadAllLines($peerScanLog)).Count
        $second = Invoke-Runtime -TrackPeerScans
        Assert-Equal 0 $second.ExitCode "A ready runtime should be reusable. Output:`n$($second.Output)"
        $callsAfterReuse = @([IO.File]::ReadAllLines($npmLog)).Count
        Assert-Equal $callsBeforeReuse $callsAfterReuse 'A ready immutable version should not run npm again'
        $scansAfterReuse = @([IO.File]::ReadAllLines($peerScanLog)).Count
        Assert-Equal $scansBeforeReuse $scansAfterReuse 'A ready immutable runtime must not scan package metadata again'
    }

    Invoke-Test 'NoOpen appends the DSH browser flag exactly once' {
        [IO.File]::WriteAllText($nodeLog, '', [Text.Encoding]::ASCII)

        $result = Invoke-Runtime -NoOpen

        Assert-Equal 0 $result.ExitCode "NoOpen runtime should succeed. Output:`n$($result.Output)"
        $nodeCall = [IO.File]::ReadAllText($nodeLog)
        Assert-Match $nodeCall '@deepseek-ai\\dsh\\lib\\bin\.js web --no-open' 'DSH must receive --no-open'
        Assert-Equal 1 ([regex]::Matches($nodeCall, '--no-open').Count) 'DSH must receive --no-open exactly once'
    }

    Invoke-Test 'PrepareOnly validates a candidate without executing Node' {
        $candidateRoot = Join-Path $profileRoot 'dsh-launch\runtime-candidate'
        [IO.File]::WriteAllText($nodeLog, '', [Text.Encoding]::ASCII)
        $result = Invoke-Runtime -SelectedRuntimeRoot $candidateRoot -PrepareOnly
        Assert-Equal 0 $result.ExitCode "PrepareOnly should succeed. Output:`n$($result.Output)"
        Assert-Equal '' ([IO.File]::ReadAllText($nodeLog)) 'PrepareOnly must not execute Node'
        Assert-True (Test-Path -LiteralPath (Join-Path $candidateRoot 'dsh-runtime-ready.json')) 'PrepareOnly must write the ready marker'
    }

    Invoke-Test 'repairs the known React 19 peer conflict before marking the runtime ready' {
        $conflictRuntime = Join-Path $profileRoot 'dsh-launch\runtime-react-conflict'
        $logStart = if (Test-Path -LiteralPath $npmLog) { (Get-Item -LiteralPath $npmLog).Length } else { 0 }
        $result = Invoke-Runtime -SelectedRuntimeRoot $conflictRuntime -PeerMode 'incompatible-react'
        Assert-Equal 0 $result.ExitCode "A compatible React pair should repair the published rc.8 graph. Output:`n$($result.Output)"
        $newCalls = [IO.File]::ReadAllText($npmLog).Substring([int]$logStart)
        Assert-Match $newCalls 'react@18\.3\.1' 'The repair must downgrade React to the compatible supported major'
        Assert-Match $newCalls 'react-dom@18\.3\.1' 'React and ReactDOM must remain on the same compatible version'
        $lsCalls = [regex]::Matches($newCalls, '(?m)^ls ').Count
        Assert-Equal 2 $lsCalls 'The incompatible graph must be audited before and after repair'
        $ready = Get-Content -LiteralPath (Join-Path $conflictRuntime 'dsh-runtime-ready.json') -Raw | ConvertFrom-Json
        Assert-Equal 2 $ready.SchemaVersion 'An invalid graph must never receive a legacy existence-only ready marker'
    }

    Invoke-Test 'repairs the known @opentelemetry/api peer conflict before marking the runtime ready' {
        $otelRuntime = Join-Path $profileRoot 'dsh-launch\runtime-otel-conflict'
        $logStart = if (Test-Path -LiteralPath $npmLog) { (Get-Item -LiteralPath $npmLog).Length } else { 0 }
        $result = Invoke-Runtime -SelectedRuntimeRoot $otelRuntime -PeerMode 'incompatible-otel'
        Assert-Equal 0 $result.ExitCode "A compatible @opentelemetry/api release should repair the published 0.2.x graph. Output:`n$($result.Output)"
        $newCalls = [IO.File]::ReadAllText($npmLog).Substring([int]$logStart)
        Assert-Match $newCalls '@opentelemetry/api@1\.9\.1' 'The repair must pin the highest release accepted by the SDK peer ranges'
        $lsCalls = [regex]::Matches($newCalls, '(?m)^ls ').Count
        Assert-Equal 2 $lsCalls 'The incompatible opentelemetry graph must be audited before and after repair'
        $ready = Get-Content -LiteralPath (Join-Path $otelRuntime 'dsh-runtime-ready.json') -Raw | ConvertFrom-Json
        Assert-Equal 2 $ready.SchemaVersion 'A repaired graph must receive the dependency-validation schema marker'
        Assert-Equal 'npm-ls-all' $ready.ValidatedBy 'The ready marker must identify the complete npm dependency audit'
    }

    Invoke-Test 'keeps unknown npm audit failures fatal and writes their diagnostics' {
        $unknownRuntime = Join-Path $profileRoot 'dsh-launch\runtime-unknown-audit'
        $result = Invoke-Runtime -SelectedRuntimeRoot $unknownRuntime -PeerMode 'unknown-audit-error'

        Assert-Equal 1 $result.ExitCode "An unknown dependency problem must fail. Output:`n$($result.Output)"
        $auditPath = Join-Path $unknownRuntime 'dsh-dependency-audit.log'
        Assert-Equal $true (Test-Path -LiteralPath $auditPath) 'An unknown audit failure must retain a diagnostic log'
        Assert-Match (Get-Content -LiteralPath $auditPath -Raw) 'missing: unknown-package@1\.0\.0' 'The audit log must retain npm details'
        Assert-Equal $false (Test-Path -LiteralPath (Join-Path $unknownRuntime 'dsh-runtime-ready.json')) 'A failed audit must not mark the runtime ready'
    }

    Invoke-Test 'serializes concurrent users of the shared runtime' {
        # R10 修复：以"首进程已进入受保护执行区"为信号屏障（fake node 写入
        # 入口调用日志后才睡眠，而该调用发生在运行时互斥体内），再启动第二
        # 个进程；固定时间只用于超时保护，失败时保存子进程诊断信息。
        [IO.File]::WriteAllText($nodeLog, '', [Text.Encoding]::ASCII)
        $processes = @()
        try {
            foreach ($delay in @('2', '')) {
                $startInfo = [Diagnostics.ProcessStartInfo]::new()
                $startInfo.FileName = 'powershell.exe'
                $startInfo.Arguments = "-NoProfile -ExecutionPolicy Bypass -File `"$runtimeScript`" -Version 0.1.0-rc.8 -RuntimeRoot `"$runtimeRoot`" -DshArguments web"
                $startInfo.UseShellExecute = $false
                $startInfo.RedirectStandardOutput = $true
                $startInfo.RedirectStandardError = $true
                $startInfo.EnvironmentVariables['PATH'] = "$fakeBin;$env:PATH"
                $startInfo.EnvironmentVariables['USERPROFILE'] = $profileRoot
                $startInfo.EnvironmentVariables['DSH_TEST_NPM_LOG'] = $npmLog
                $startInfo.EnvironmentVariables['DSH_TEST_NODE_LOG'] = $nodeLog
                $startInfo.EnvironmentVariables['DSH_TEST_NODE_DELAY'] = $delay
                $processes += [Diagnostics.Process]::Start($startInfo)
                if ($processes.Count -eq 1) {
                    # 信号屏障：等首进程把入口调用写入日志（此时它已持有运行时互斥）。
                    $barrierDeadline = [DateTime]::UtcNow.AddSeconds(60)
                    while (@([IO.File]::ReadAllLines($nodeLog)).Count -eq 0) {
                        if ($processes[0].HasExited) {
                            throw "First runtime process exited before the barrier: exit $($processes[0].ExitCode), stdout: $($processes[0].StandardOutput.ReadToEnd()), stderr: $($processes[0].StandardError.ReadToEnd())"
                        }
                        if ([DateTime]::UtcNow -ge $barrierDeadline) {
                            throw 'Timed out waiting for the first runtime process to enter the protected execution region'
                        }
                        Start-Sleep -Milliseconds 100
                    }
                }
            }

            # 第二个进程此刻必然阻塞在运行时互斥上；固定时间仅用于观察窗口。
            Start-Sleep -Milliseconds 800
            $nodeLogLines = @([IO.File]::ReadAllLines($nodeLog))
            if ($nodeLogLines.Count -ne 1) {
                $diagnostics = foreach ($process in $processes) {
                    $state = if ($process.HasExited) { "exited $($process.ExitCode)" } else { 'running' }
                    "process[$state] stdout: $($process.StandardOutput.ReadToEnd()) stderr: $($process.StandardError.ReadToEnd())"
                }
                throw "Only one process may execute from the shared runtime at a time (expected: 1, actual: $($nodeLogLines.Count)). Diagnostics: $($diagnostics -join ' | ')"
            }
            foreach ($process in $processes) {
                Assert-Equal $true $process.WaitForExit(15000) 'Concurrent runtime test process did not finish'
                Assert-Equal 0 $process.ExitCode "Serialized runtime process failed: $($process.StandardError.ReadToEnd())"
            }
        } finally {
            foreach ($process in $processes) {
                if ($process -and -not $process.HasExited) { Stop-Process -Id $process.Id -Force -ErrorAction SilentlyContinue }
            }
        }
    }

    Invoke-Test 'rejects a runtime root outside the launcher-owned profile directory' {
        $unsafeRoot = Join-Path $testRoot 'not-launcher-owned'
        $sentinel = Join-Path $unsafeRoot 'sentinel.txt'
        New-Item -ItemType Directory -Force -Path $unsafeRoot | Out-Null
        Set-Content -LiteralPath $sentinel -Value 'keep' -Encoding ASCII

        $result = Invoke-UnsafeRuntime -UnsafeRoot $unsafeRoot
        Assert-Equal 1 $result.ExitCode "An unsafe runtime root should be rejected. Output:`n$($result.Output)"
        Assert-Equal $true (Test-Path -LiteralPath $sentinel) 'Rejecting an unsafe root must not delete its existing files'
    }

    Invoke-Test 'rejects a junction runtime root pointing outside the launch root' {
        # R2 复现：受管 launch root 内的 junction 指向边界之外的已就绪夹具，
        # 读取准备入口必须拒绝，且外部哨兵保持不变。
        $outsideRoot = Join-Path $testRoot 'outside-junction-target'
        New-Item -ItemType Directory -Force -Path $outsideRoot | Out-Null
        $outsideSentinel = Join-Path $outsideRoot 'sentinel.txt'
        Set-Content -LiteralPath $outsideSentinel -Value 'keep' -Encoding ASCII
        New-FakeReadyRuntime -Root $outsideRoot -DshVersion '0.1.0-rc.8'

        $junctionRoot = Join-Path $profileRoot 'dsh-launch\runtime-alias'
        New-Item -ItemType Junction -Path $junctionRoot -Target $outsideRoot | Out-Null
        try {
            $result = Invoke-Runtime -SelectedRuntimeRoot $junctionRoot -PrepareOnly
            Assert-Equal 1 $result.ExitCode "A junction runtime root must be rejected. Output:`n$($result.Output)"
            Assert-Match $result.Output 'reparse point' 'The rejection must explain the physical boundary violation'
            Assert-Equal $true (Test-Path -LiteralPath $outsideSentinel) 'The junction target must remain untouched'
            Assert-Equal $false (Test-Path -LiteralPath (Join-Path $junctionRoot 'dsh-runtime-ready.json.new')) `
                'A rejected junction runtime must not be modified'
        } finally {
            [IO.Directory]::Delete($junctionRoot)
        }
    }

    Invoke-Test 'rejects unsupported Node versions before preparing the runtime' {
        $npmLogStart = if (Test-Path -LiteralPath $npmLog) { (Get-Item -LiteralPath $npmLog).Length } else { 0 }
        $rejectedRoot = Join-Path $profileRoot 'dsh-launch\runtime-node-rejected'

        $missing = Invoke-Runtime -SelectedRuntimeRoot $rejectedRoot -NodeVersion 'NONE'
        Assert-Equal 1 $missing.ExitCode 'A missing Node.js must fail runtime preparation'
        Assert-Match $missing.Output 'nodejs\.org' 'A missing Node.js error should point at the download page'
        Assert-Match $missing.Output '\^22\.19\.0' 'A missing Node.js error must state the required version range'

        $old = Invoke-Runtime -SelectedRuntimeRoot $rejectedRoot -NodeVersion 'v18.19.0'
        Assert-Equal 1 $old.ExitCode 'An unsupported Node.js version must fail runtime preparation'
        Assert-Match $old.Output 'v18\.19\.0' 'The error must report the current Node.js version'
        Assert-Match $old.Output '\^22\.19\.0 \|\| >=24' 'The error must state the required version range'
        Assert-Match $old.Output '(?i)nvm|nodejs\.org' 'The error must suggest an upgrade path'

        $npmCallsAfter = if (Test-Path -LiteralPath $npmLog) { [IO.File]::ReadAllText($npmLog) } else { '' }
        Assert-Equal $npmLogStart ([int]$npmCallsAfter.Length) 'A rejected Node.js environment must not reach npm at all'
        Assert-Equal $false (Test-Path -LiteralPath (Join-Path $rejectedRoot 'dsh-runtime-ready.json')) `
            'A rejected Node.js environment must not mark any runtime ready'
    }

    Invoke-Test 'restores the previous runtime when a replacement version fails to prepare' {
        $swapFailRoot = Join-Path $profileRoot 'dsh-launch\runtime-swap-fail'
        New-FakeReadyRuntime -Root $swapFailRoot -DshVersion '0.1.0-rc.7'
        $launchDir = Split-Path -Parent $swapFailRoot

        $result = Invoke-Runtime -SelectedRuntimeRoot $swapFailRoot -PeerMode 'install-fails'
        Assert-Equal 1 $result.ExitCode 'A failed replacement preparation must fail the launch'

        Assert-Equal $true (Test-Path -LiteralPath (Join-Path $swapFailRoot 'node_modules\@deepseek-ai\dsh\lib\bin.js')) `
            'A failed candidate preparation must not remove the existing runtime entrypoint'
        $marker = Get-Content -LiteralPath (Join-Path $swapFailRoot 'dsh-runtime-ready.json') -Raw | ConvertFrom-Json
        Assert-Equal '0.1.0-rc.7' $marker.Version 'The existing runtime marker must remain unchanged'
        $leftovers = @(Get-ChildItem -LiteralPath $launchDir -Directory -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -match '^runtime-retired-|^runtime-staging-' })
        Assert-Equal 0 $leftovers.Count 'Preparation must not create retired or staging directories'
    }

    Invoke-Test 'replaces an older installed runtime only after full validation succeeds' {
        $swapOkRoot = Join-Path $profileRoot 'dsh-launch\runtime-swap-ok'
        New-FakeReadyRuntime -Root $swapOkRoot -DshVersion '0.1.0-rc.7'
        $launchDir = Split-Path -Parent $swapOkRoot

        $result = Invoke-Runtime -SelectedRuntimeRoot $swapOkRoot
        Assert-Equal 0 $result.ExitCode "A successful replacement must launch. Output:`n$($result.Output)"
        $marker = Get-Content -LiteralPath (Join-Path $swapOkRoot 'dsh-runtime-ready.json') -Raw | ConvertFrom-Json
        Assert-Equal '0.1.0-rc.8' $marker.Version 'Only a fully validated new version may become the active runtime'
        Assert-Equal $true (Test-Path -LiteralPath (Join-Path $swapOkRoot 'node_modules\@deepseek-ai\dsh\lib\bin.js')) `
            'The swapped-in runtime must contain the DSH entrypoint'
        $leftovers = @(Get-ChildItem -LiteralPath $launchDir -Directory -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -match '^runtime-retired-|^runtime-staging-' })
        Assert-Equal 0 $leftovers.Count 'A successful swap must clean up its side-by-side directories'
    }

    Write-Host "All $script:Passed runtime preparation behavior tests passed."
} finally {
    if (Test-Path -LiteralPath $testRoot) {
        Remove-Item -LiteralPath $testRoot -Recurse -Force
    }
}

exit 0

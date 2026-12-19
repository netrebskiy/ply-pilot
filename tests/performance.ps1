param(
    [string]$Profile,
    [switch]$CheckRecovery,
    [switch]$Enforce144,
    [switch]$Enforce240
)
$ErrorActionPreference = 'Stop'
if ($Enforce144 -and $Enforce240) { throw 'Select one frame budget' }
$budget = if ($Enforce240) { 1000.0/240 } else { 1000.0/144 }

Push-Location (Join-Path $PSScriptRoot '..')
try {
    $missed = $false
    if ($CheckRecovery) {
        odin build src -out:.build/recovery-test.exe -collection:ext=./ext -vet -strict-style -define:TEST_DEVICE_LOSS=true -subsystem:windows
        if ($LASTEXITCODE) { throw 'Device recovery build failed' }
        $process = [System.Diagnostics.Process]::new()
        try {
            $process.StartInfo.FileName = Join-Path $PWD '.build/recovery-test.exe'
            $process.StartInfo.Arguments = '--startup-benchmark --port 0 tests/golden/offset-objects.plyp'
            $process.StartInfo.UseShellExecute = $false
            $process.StartInfo.WindowStyle = 'Hidden'
            $process.StartInfo.RedirectStandardError = $true
            [void]$process.Start()
            $log = $process.StandardError.ReadToEndAsync()
            if (!$process.WaitForExit(60000)) {
                $process.Kill()
                throw 'Device recovery timed out'
            }
            $log.Result
            if ($process.ExitCode -ne 0 -or $log.Result -notmatch 'Restored D3D11 renderer \(hardware\)') {
                throw 'Simulated device loss did not recover on hardware'
            }
        } finally { $process.Dispose() }
    }
    if ($Profile) {
        # GPU timestamps arrive several frames late. Only interval_ms measures
        # the recorded cadence. Keep transitions and long stalls in the sample.
        $rows = Import-Csv -LiteralPath $Profile
        $software = @($rows | Where-Object { $_.software_renderer -eq 'true' })
        if ($software.Count) {
            Write-Warning "$($software.Count) software-rendered frames. Hardware performance cannot be certified."
            $missed = $true
        }
        if ($Enforce240) {
            $gpu = @{}
            $previous = $null
            $invalid = 0
            foreach ($row in $rows) {
                $frame = [long]$row.frame
                if (($null -ne $previous -and $frame -ne $previous+1) -or
                    !([double]$row.interval_ms -gt 0) -or $row.software_renderer -ne 'false' -or
                    !$row.cpu_ms -or !$row.projection_ms) { $invalid++ }
                $previous = $frame
                if ([long]$row.gpu_frame -gt 0 -and [long]$row.gpu_frame -le $frame -and $row.gpu_ms -and [double]$row.gpu_ms -ge 0) {
                    $gpu[$row.gpu_frame] = [double]$row.gpu_ms
                }
            }
            # Match delayed timestamps to captured frames, excluding pre-roll.
            $gpuTimes = @($rows | ForEach-Object { if ($gpu.ContainsKey($_.frame)) { $gpu[$_.frame] } })
            $missing = $rows.Count - $gpuTimes.Count
            "Recorded frames=$($rows.Count) incomplete, discontinuous or unverified hardware=$invalid GPU missing=$missing (including undrained tail)"
            if ($invalid -or $missing) { $missed = $true }
            foreach ($field in 'cpu_ms','gpu_ms') {
                $times = @(if ($field -eq 'gpu_ms') { $gpuTimes } else { $rows | ForEach-Object { [double]$_.cpu_ms } })
                if (!$times.Count) { continue }
                $over = @($times | Where-Object { $_ -gt $budget }).Count
                "$field n=$($times.Count) max=$(($times | Measure-Object -Maximum).Maximum) over budget=$over"
                if ($over) { $missed = $true }
            }
        }
        $blocked = @($rows | Where-Object { [double]$_.projection_ms -gt $budget })
        if ($blocked.Count) {
            $peak = $blocked | Sort-Object { [double]$_.projection_ms } -Descending | Select-Object -First 1
            Write-Warning "UI projection exceeded budget on $($blocked.Count) frames. Worst frame $($peak.frame) took $($peak.projection_ms) ms."
            $missed = $true
        }
        $groups = $rows | Where-Object { [double]$_.interval_ms -gt 0 } |
            Group-Object tool,transform
        if (!$groups) { throw 'No positive frame intervals' }
        $zoomOut = @($rows | Where-Object { [double]$_.wheel -lt 0 })
        if ($zoomOut.Count) {
            $worst = $zoomOut | Sort-Object { [double]$_.vector_ms } -Descending | Select-Object -First 1
            'Zoom out n={0} worst vector frame={1} vector={2} submit={3} ms' -f $zoomOut.Count,$worst.frame,$worst.vector_ms,$worst.submit_ms
            foreach ($field in 'stroke_bytes','ui_bytes') {
                if ($worst.PSObject.Properties[$field]) {
                    '{0} total={1}' -f $field,($zoomOut | Measure-Object -Property $field -Sum).Sum
                }
            }
        }
        foreach ($group in $groups) {
            $ms = @($group.Group | ForEach-Object { [double]$_.interval_ms } | Sort-Object)
            $over = @($ms | Where-Object { $_ -gt $budget }).Count
            $missed = $missed -or $over -gt 0
            if (!$Enforce240) {
                '{0} n={1} p95={2} max={3} ms over budget={4}' -f $group.Name,$ms.Count,$ms[[math]::Ceiling(0.95*$ms.Count)-1],$ms[-1],$over
                continue
            }
            $mid = [math]::Floor($ms.Count/2)
            $median = ($ms[$mid]+$ms[$ms.Count-1-$mid])/2
            '{0} n={1} median={5} p95={2} max={3} ms over budget={4}' -f $group.Name,$ms.Count,$ms[[math]::Ceiling(0.95*$ms.Count)-1],$ms[-1],$over,$median
        }
    } else {
        .\build.bat shaders
        if ($LASTEXITCODE) { throw 'Shader compilation failed' }
        $names = 'main.test_arrange_artwork_input,main.test_arrange_motion_history'
        $options = @('-out:.build/performance.exe','-collection:ext=./ext','-vet','-strict-style','-o:speed',
            '-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true','-define:ODIN_TEST_THREADS=1',
            "-define:ODIN_TEST_NAMES=$names")
        $result = odin test src @options
        $result
        if ($LASTEXITCODE) { throw 'Arrange motion benchmark or test failed' }
    }
    if ($Enforce144 -and $missed) { throw '144 Hz budget exceeded' }
    if ($Enforce240 -and $missed) { throw '240 Hz budget exceeded or samples incomplete' }
} finally { Pop-Location }

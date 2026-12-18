param(
    [ValidateRange(10000, 2000000)][int]$Items = 79642,
    [string]$Profile,
    [string]$EngraveProject,
    [switch]$ExperimentA,
    [switch]$CheckRecovery,
    [switch]$Enforce144,
    [switch]$Enforce240
)
$ErrorActionPreference = 'Stop'
if ($Enforce144 -and $Enforce240) { throw 'Select one frame budget' }
$budget = if ($Enforce240) { 1000.0/240 } else { 1000.0/144 }

function Test-InteractionBudget($lines, $count, $limit) {
    # The Odin over-budget counts use 144 Hz. Only reported peaks can
    # establish a miss at another rate. Worker latency is asynchronous.
    Write-Host '240 Hz offscreen peaks (ms). Reference streams, worker latency and 144 Hz miss counts excluded.'
    $required = @("Dense $count mode 0 GPU n=18 ", "Dense $count mode 1 GPU n=18 ",
        'Interactive drag nodes=false UI n=24 ', 'Interactive drag nodes=true UI n=24 ',
        'Zoom worker stream=true .*GPU n=6 ', 'Interaction motion part n=5 ', 'Interaction motion creation n=11 ')
    foreach ($scene in 'line','mixed') {
        foreach ($action in 'enter','pick','add','subtract','replace','clear','reselect','begin','preview','cancel','commit','undo','redo','exit') {
            $required += "Interaction nodes $($scene)_$action n=5 "
        }
    }
    if ($count -ge 200000) { $required += @('Pan mode 0 trim=true .*GPU n=12 ', 'Pan mode 1 trim=true .*GPU n=12 ') }
    $ok = $true
    foreach ($pattern in $required) {
        if (!($lines -match "^$pattern.*max \d+\.\d+ ms")) {
            Write-Warning "Missing timing series matching $pattern"
            $ok = $false
        }
    }
    foreach ($line in $lines) {
        if ($line -notmatch '^(Initial |Rebuild |Project load |Zoom setup |Zoom worker stream=true |Projection (first|setup) |Dense (pick|edit snap|node entry|\d+ mode) |Selection |First snap |Interaction |Interactive drag |Pan mode \d+ trim=true )') { continue }
        $values = [regex]::Matches($line,'(?:max|dispatch|commit|first canvas|submit|command|worst UI|first UI|entry CPU|setup UI|publish|CPU peak|pick|edit snap|after press|refresh) (\d+\.\d+)')
        if (!$values.Count -or $line -match ' n=0 ' -or ($line -match '^Interaction ' -and $line -notmatch ' n=[1-9]\d* median \d+\.\d+ max \d+\.\d+ ms')) {
            Write-Warning "Incomplete timing. $line"
            $ok = $false
        }
        foreach ($value in $values) {
            if ([double]$value.Groups[1].Value -gt $limit) {
                Write-Warning "240 Hz peak exceeded. $line"
                $ok = $false
                break
            }
        }
    }
    return $ok
}

Push-Location (Join-Path $PSScriptRoot '..')
try {
    $missed = $false
    if ($ExperimentA) {
        if ($Profile -or $EngraveProject -or $CheckRecovery -or $Enforce240 -or $PSBoundParameters.ContainsKey('Items')) {
            throw 'Run the fixed Experiment A replay separately. Use -Enforce144 for optimized timing.'
        }
        .\build.bat shaders
        if ($LASTEXITCODE) { throw 'Shader compilation failed' }
        $names = 'main.test_arrange_first_draw,main.test_arrange_artwork_input,main.test_node_interactions,main.test_node_resident_preview,main.test_arrange_motion_history,main.test_part_fill_pose,main.test_engraving_preview,main.test_projected_fill_generation_sync'
        $options = @('-out:build/experiment-a.exe','-collection:ext=./ext','-vet','-strict-style',
            '-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true','-define:ODIN_TEST_THREADS=1',"-define:ODIN_TEST_NAMES=$names")
        if ($Enforce144) { $options += '-o:speed' }
        $result = odin test src @options
        $result
        if ($LASTEXITCODE) { throw 'Experiment A interaction or geometry check failed' }
        foreach ($size in 127..129) {
            foreach ($linked in 'true','false') {
                $rows = @($result -match "^Experiment A items=$size linked=$linked ")
                if ($rows.Count -ne 1 -or $rows[0] -notmatch 'software=(true|false) modes n=([1-9]\d*) max [\d.]+ ms drag n=([1-9]\d*) max [\d.]+ ms over budget (\d+)$') {
                    throw "Missing replay measurements for $size items, linked=$linked"
                }
                if ($Matches[1] -eq 'true' -or [int]$Matches[4] -gt 0) { $missed = $true }
            }
        }
        if ($Enforce144 -and $missed) { throw 'Experiment A exceeded 6.94 ms or used software rendering' }
        return
    }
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
    if ($Profile -and $EngraveProject) { throw 'Run profile analysis and project replay separately' }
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
            foreach ($field in 'projected_bytes','stroke_bytes','ui_bytes') {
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
        $names = 'main.test_initial_scene,main.test_engraving_gpu,main.test_engraving_preview,main.test_dense_canvas,main.test_part_fill_pose'
        if ($Enforce144 -or $Enforce240) {
            $names += ',main.test_arrange_first_draw,main.test_arrange_local_queries,main.test_node_interactions,main.test_node_resident_preview,main.test_arrange_motion_history'
        }
        $options = @('-out:.build/performance.exe','-collection:ext=./ext','-vet','-strict-style','-o:speed',
            '-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true','-define:ODIN_TEST_THREADS=1',
            "-define:ODIN_TEST_NAMES=$names",
            "-define:INITIAL_ITEMS=$([Math]::Max(32768,$Items))","-define:DENSE_ITEMS=$Items")
        if ($Enforce144 -or $Enforce240) { $options += @("-define:NODE_ITEMS=$Items","-define:LOCAL_ITEMS=$Items") }
        if ($EngraveProject) {
            $project = (Resolve-Path -LiteralPath $EngraveProject).Path.Replace('\','/')
            $options += @("-define:ENGRAVE_PROJECT=$project",'-define:ZOOM_ITEMS=79642')
        }
        $result = odin test src @options
        $result
        if ($LASTEXITCODE) { throw 'Canvas benchmark or reference test failed' }
        if ($Enforce144 -or $Enforce240) {
            foreach ($scene in 'line','mixed','linked') {
                foreach ($phase in 'enter','pick','add','begin','snap','move','reverse','cancel','restart','pose','release','undo','redo','exit') {
                    $rows = @($result -match "^Local $scene $phase items=$Items visible=\d+ n=30 ")
                    if ($rows.Count -ne 1 -or $rows[0] -notmatch 'cold ([\d.]+) median [\d.]+ p95 [\d.]+ max ([\d.]+) misses \d+ .*visited \d+ candidates \d+$') {
                        throw "Incomplete local replay for $scene $phase"
                    }
                    if ([double]$Matches[1] -gt $budget -or [double]$Matches[2] -gt $budget) {
                        Write-Warning "Local replay exceeded budget. $($rows[0])"
                        $missed = $true
                    }
                }
            }
        }
        if ((Get-FileHash .build/out/part-initial.png).Hash -eq (Get-FileHash .build/out/part-live.png).Hash) {
            throw 'Moving the part did not change its fill'
        }
        if ((Get-FileHash .build/out/rebuilt.png).Hash -eq (Get-FileHash .build/out/initial-reference.png).Hash) {
            throw 'The engraving edit did not change any pixels'
        }
        foreach ($pair in @(@('initial-prepared','initial-reference'),@('rebuilt','rebuilt-reference'),@('rebuilt-undo','initial-reference'),@('handles','handles-reference'),@('handles-instanced','handles-reference'),@('rings','rings-linear'))) {
            $actual = Get-FileHash -LiteralPath ".build/out/$($pair[0]).png"
            $reference = Get-FileHash -LiteralPath ".build/out/$($pair[1]).png"
            if ($actual.Hash -ne $reference.Hash) { throw "GPU reference mismatch for $($pair[0])" }
        }
        if ($Enforce240) {
            $missed = !(Test-InteractionBudget $result $Items $budget) -or $missed
        } else {
            $samples = @($result | Select-String '(?:GPU n=18|Interactive drag nodes=\w+ UI n=24) .*over budget (\d+)')
            if ($samples.Count -ne 4) { throw 'Incomplete GPU or interactive drag samples' }
            foreach ($sample in $samples) {
                if ([int]$sample.Matches[0].Groups[1].Value -gt 0) { $missed = $true }
            }
            # Include short-lived UI work that steady GPU samples cannot see.
            # The CPU reference stream is intentionally outside the production path.
            foreach ($line in $result) {
                if ($line -notmatch '^(Initial |Rebuild |Zoom setup |Zoom worker stream=true|Projection first UI |Projection setup |Dense node entry CPU )') { continue }
                foreach ($measurement in [regex]::Matches($line,'(?:steps max|dispatch|commit|first canvas|submit|command|worst UI|CPU mean [\d.]+ max|later max|first UI|entry CPU) ([\d.]+)')) {
                    if ([double]$measurement.Groups[1].Value -gt 1000.0/144) {
                        Write-Warning "UI budget exceeded. $line"
                        $missed = $true
                        break
                    }
                }
            }
        }
        Add-Type -AssemblyName System.Drawing
        foreach ($name in 'dense.png','dense-timing.png') {
            $image = [System.Drawing.Bitmap]::new((Resolve-Path ".build/out/$name").Path)
            try {
                foreach ($x in 1,80,158) {
                    if ($image.GetPixel($x,12).ToArgb() -ne [System.Drawing.Color]::FromArgb(32,200,128).ToArgb()) {
                        throw "Missing control in $name"
                    }
                }
            } finally { $image.Dispose() }
        }
    }
    if ($Enforce144 -and $missed) { throw '144 Hz budget exceeded' }
    if ($Enforce240 -and $missed) { throw '240 Hz budget exceeded or samples incomplete' }
} finally { Pop-Location }

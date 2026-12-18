param(
    [ValidateRange(10000, 2000000)][int]$Items = 79642,
    [string]$Profile,
    [string]$EngraveProject,
    [switch]$CheckRecovery,
    [switch]$Enforce144
)
$ErrorActionPreference = 'Stop'
Push-Location (Join-Path $PSScriptRoot '..')
try {
    $missed = $false
    if ($CheckRecovery) {
        odin build src -out:build/recovery-test.exe -collection:ext=./ext -vet -strict-style -define:TEST_DEVICE_LOSS=true -subsystem:windows
        if ($LASTEXITCODE) { throw 'Device recovery build failed' }
        $process = [System.Diagnostics.Process]::new()
        try {
            $process.StartInfo.FileName = Join-Path $PWD 'build/recovery-test.exe'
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
        $blocked = @($rows | Where-Object { [double]$_.projection_ms -gt 1000.0/144 })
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
            $over = @($ms | Where-Object { $_ -gt 1000.0/144 }).Count
            $missed = $missed -or $over -gt 0
            '{0} n={1} p95={2} max={3} ms over budget={4}' -f $group.Name,$ms.Count,$ms[[math]::Ceiling(0.95*$ms.Count)-1],$ms[-1],$over
        }
    } else {
        .\build.bat shaders
        if ($LASTEXITCODE) { throw 'Shader compilation failed' }
        $options = @('-out:build/performance.exe','-collection:ext=./ext','-vet','-strict-style','-o:speed',
            '-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true','-define:ODIN_TEST_THREADS=1',
            '-define:ODIN_TEST_NAMES=main.test_initial_scene,main.test_engraving_gpu,main.test_engraving_preview,main.test_dense_canvas,main.test_part_fill_pose',
            "-define:INITIAL_ITEMS=$([Math]::Max(32768,$Items))","-define:DENSE_ITEMS=$Items")
        if ($EngraveProject) {
            $project = (Resolve-Path -LiteralPath $EngraveProject).Path.Replace('\','/')
            $options += @("-define:ENGRAVE_PROJECT=$project",'-define:ZOOM_ITEMS=79642')
        }
        $result = odin test src @options
        $result
        if ($LASTEXITCODE) { throw 'Canvas benchmark or reference test failed' }
        if ((Get-FileHash build/out/part-initial.png).Hash -eq (Get-FileHash build/out/part-live.png).Hash) {
            throw 'Moving the part did not change its fill'
        }
        if ((Get-FileHash build/out/rebuilt.png).Hash -eq (Get-FileHash build/out/initial-reference.png).Hash) {
            throw 'The engraving edit did not change any pixels'
        }
        foreach ($pair in @(@('initial-prepared','initial-reference'),@('rebuilt','rebuilt-reference'),@('rebuilt-undo','initial-reference'),@('handles','handles-reference'),@('handles-instanced','handles-reference'),@('rings','rings-linear'))) {
            $actual = Get-FileHash -LiteralPath "build/out/$($pair[0]).png"
            $reference = Get-FileHash -LiteralPath "build/out/$($pair[1]).png"
            if ($actual.Hash -ne $reference.Hash) { throw "GPU reference mismatch for $($pair[0])" }
        }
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
        Add-Type -AssemblyName System.Drawing
        foreach ($name in 'dense.png','dense-timing.png') {
            $image = [System.Drawing.Bitmap]::new((Resolve-Path "build/out/$name").Path)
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
} finally { Pop-Location }

param(
    [ValidateRange(32768, 2000000)][int]$Items = 79642,
    [string]$Profile,
    [string]$EngraveProject,
    [switch]$Enforce144
)
$ErrorActionPreference = 'Stop'
Push-Location (Join-Path $PSScriptRoot '..')
try {
    $missed = $false
    if ($Profile -and $EngraveProject) { throw 'Run profile analysis and project replay separately' }
    if ($Profile) {
        # GPU timestamps arrive several frames late. Only interval_ms measures
        # the recorded cadence. Keep transitions and long stalls in the sample.
        $rows = Import-Csv -LiteralPath $Profile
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
        odin test src -collection:ext=./ext -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -define:ODIN_TEST_NAMES=test_initial_scene "-define:INITIAL_ITEMS=$Items"
        if ($LASTEXITCODE) { throw 'Initial scene test failed' }
        if ((Get-FileHash build/out/rebuilt.png).Hash -eq (Get-FileHash build/out/initial-reference.png).Hash) {
            throw 'The engraving edit did not change any pixels'
        }
        odin test src -collection:ext=./ext -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -define:ODIN_TEST_NAMES=test_engraving_gpu
        if ($LASTEXITCODE) { throw 'GPU reference test failed' }
        foreach ($pair in @(@('initial-prepared','initial-reference'),@('rebuilt','rebuilt-reference'),@('rebuilt-undo','initial-reference'),@('handles','handles-reference'),@('handles-instanced','handles-reference'),@('rings','rings-linear'))) {
            $actual = Get-FileHash -LiteralPath "build/out/$($pair[0]).png"
            $reference = Get-FileHash -LiteralPath "build/out/$($pair[1]).png"
            if ($actual.Hash -ne $reference.Hash) { throw "GPU reference mismatch for $($pair[0])" }
        }
        if ($EngraveProject) {
            $project = (Resolve-Path -LiteralPath $EngraveProject).Path.Replace('\','/')
            odin test src -collection:ext=./ext -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -define:ODIN_TEST_NAMES=test_engraving_preview "-define:ENGRAVE_PROJECT=$project" -define:ZOOM_ITEMS=79642
            if ($LASTEXITCODE) { throw 'Project preview test failed' }
        }
        $result = odin test src -collection:ext=./ext -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -define:ODIN_TEST_NAMES=test_dense_canvas "-define:DENSE_ITEMS=$Items"
        $result
        if ($LASTEXITCODE) { throw 'Dense test failed' }
        $samples = @($result | Select-String 'GPU n=18 .*over budget (\d+)')
        if ($samples.Count -ne 2) { throw 'Incomplete GPU samples' }
        foreach ($sample in $samples) {
            if ([int]$sample.Matches[0].Groups[1].Value -gt 0) { $missed = $true }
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

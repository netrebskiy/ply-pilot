param(
    [ValidateRange(32768, 2000000)][int]$Items = 79642,
    [string]$Profile,
    [switch]$Enforce144
)
$ErrorActionPreference = 'Stop'
Push-Location (Join-Path $PSScriptRoot '..')
try {
    $missed = $false
    if ($Profile) {
        # GPU timestamps arrive several frames late. Only interval_ms measures
        # the recorded cadence. Keep transitions and long stalls in the sample.
        $rows = Import-Csv -LiteralPath $Profile
        $groups = $rows | Where-Object { [double]$_.interval_ms -gt 0 } |
            Group-Object tool,transform
        if (!$groups) { throw 'No positive frame intervals' }
        foreach ($group in $groups) {
            $ms = @($group.Group | ForEach-Object { [double]$_.interval_ms } | Sort-Object)
            $over = @($ms | Where-Object { $_ -gt 1000.0/144 }).Count
            $missed = $missed -or $over -gt 0
            '{0} n={1} p95={2} max={3} ms over budget={4}' -f $group.Name,$ms.Count,$ms[[math]::Ceiling(0.95*$ms.Count)-1],$ms[-1],$over
        }
    } else {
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

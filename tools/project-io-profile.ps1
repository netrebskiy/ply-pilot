param([string]$Executable = ".build/io-window.exe", [int]$Trials = 11, [string]$Output = ".build/io-window.csv")
$ErrorActionPreference = "Stop"
$fixtures = @("tests/golden/offset-objects.plyp", ".build/history-scale.plyp", ".build/out/guided/current/guided-copy.plyp", ".build/recover354/active.plyp")
$rows = foreach ($file in $fixtures) {
    if (!(Test-Path -LiteralPath $file)) { Write-Warning "Missing $file"; continue }
    for ($trial = 0; $trial -lt $Trials; $trial++) {
        $process = Start-Process -FilePath $Executable -ArgumentList "--startup-benchmark",$file -PassThru -WindowStyle Hidden
        if (!$process.WaitForExit(60000) -or $process.ExitCode -ne 0) { throw "Windowed benchmark failed for $file" }
        $times = @{}
        $samples = Import-Csv -LiteralPath .build/startup.csv
        foreach ($sample in $samples) { $times[$sample.stage] = [double]$sample.elapsed_ms }
        $row = [ordered]@{file=$file;trial=$trial;peakMB=[math]::Round($samples[-1].peak_resident / 1MB,1)}
        foreach ($key in "model_present","orbit_present","arrange_present","load_finished","upload_begin","upload_end") {
            if ($times.ContainsKey($key)) { $row[$key] = [math]::Round($times[$key] - $times.open_request,3) }
            else { $row[$key] = $null }
        }
        foreach ($field in "mesh_ms","edges_ms","analysis_ms","tess_ms") { $row[$field] = $samples[-1].$field }
        [pscustomobject]$row
    }
}
$rows | Export-Csv -NoTypeInformation -LiteralPath $Output


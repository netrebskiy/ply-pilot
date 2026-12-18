param(
    [ValidateRange(1,1000)][int]$Runs = 50,
    [string]$Exe = 'build\PlyPilot.exe',
    [string]$Project,
    [switch]$CheckEmptyMemory
)
$ErrorActionPreference = 'Stop'
Push-Location "$PSScriptRoot\.."
try {
    $arguments = @('--startup-benchmark','--port','0')
    if ($Project) {
        if ($Project -notlike '*.plyp') { throw 'Expected a .plyp project' }
        $arguments += '"{0}"' -f (Resolve-Path -LiteralPath $Project).Path
    }
    $samples = foreach ($i in 1..$Runs) {
        $process = Start-Process -FilePath $Exe -ArgumentList $arguments -WindowStyle Hidden -PassThru
        if (!$process.WaitForExit(30000)) { $process.Kill(); throw "Launch $i timed out" }
        if ($process.ExitCode -ne 0) { throw "Launch $i failed with $($process.ExitCode)" }
        $rows = Import-Csv .build\startup.csv
        if ('ready' -notin $rows.stage -or 'present' -notin $rows.stage) { throw 'Incomplete first frame' }
        if ($Project -and 'load_finished' -notin $rows.stage) { throw 'Incomplete project launch' }
        foreach ($row in $rows) {
            [pscustomobject]@{
                Run=$i; Stage=$row.stage; Ms=[double]$row.elapsed_ms
                PrivateMiB=[long]$row.private_bytes/1MB
                ResidentMiB=[long]$row.resident_bytes/1MB
                PeakPrivateMiB=[long]$row.peak_private/1MB
                PeakResidentMiB=[long]$row.peak_resident/1MB
                OwnedBlobBytes=$row.owned_blobs; SnapshotUsed=$row.snapshot_used
                UndoBytes=$row.undo_items; UiBytes=$row.ui_bytes; TargetBytes=$row.target_bytes
                MappedBlobBytes=$row.mapped_blobs; WorkerReserved=$row.worker_reserved; WorkerCommitted=$row.worker_committed
            }
        }
    }
    $samples | Export-Csv .build\startup-runs.csv -NoTypeInformation
    $samples | Group-Object Stage | ForEach-Object {
        $times = $_.Group.Ms | Sort-Object
        [pscustomobject]@{
            Stage=$_.Name
            Median=($times[[math]::Floor(($Runs-1)/2)] + $times[[math]::Floor($Runs/2)])/2
            P95=$times[[math]::Ceiling(0.95*$Runs)-1]
            Worst=$times[-1]
            MaxPrivateMiB=($_.Group.PrivateMiB | Measure-Object -Maximum).Maximum
            MaxResidentMiB=($_.Group.ResidentMiB | Measure-Object -Maximum).Maximum
        }
    }
    if ($CheckEmptyMemory -and !$Project) {
        foreach ($s in $samples | Where-Object Stage -eq ready) {
            if ($s.PrivateMiB -le 0 -or $s.ResidentMiB -le 0) { throw 'Missing process memory counters' }
            if ($s.PrivateMiB -gt 10 -or $s.ResidentMiB -gt 10) {
                throw "Empty window exceeded 10 MiB on run $($s.Run). See .build/startup-runs.csv"
            }
        }
    }
} finally { Pop-Location }

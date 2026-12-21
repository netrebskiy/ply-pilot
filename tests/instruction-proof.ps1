# Run with Windows PowerShell 5.1 after build.bat. Use the OS PDF engine, independently of Ply Pilot.
param([string]$Document = '.build/out/reverse/manual.pdf', [int]$Dpi = 150, [string]$Prefix = '.build/out/reverse/proof', [switch]$All)
$ErrorActionPreference='Stop'
if ($All) {
    & $PSCommandPath
    & $PSCommandPath -Document .build/out/reverse/subset.pdf -Prefix .build/out/reverse/subset
    if ((Get-FileHash .build/out/reverse/proof-2-150.png).Hash -ne (Get-FileHash .build/out/reverse/subset-1-150.png).Hash) {
        throw 'Standalone page 2 differs from the complete manual'
    }
    & $PSCommandPath -Document .build/out/reverse/manual-300.pdf -Dpi 300
    & $PSCommandPath -Document .build/out/pulley.pdf -Dpi 300 -Prefix .build/out/pulley
    & $PSCommandPath -Document .build/out/contact-600.pdf -Dpi 600 -Prefix .build/out/contact-proof
    & $PSCommandPath -Document .build/out/instruction_art/art.pdf -Prefix .build/out/instruction_art/proof
    $folder = '.build/out/camera-proof'
    $run = Start-Process -FilePath build/PlyPilot.exe -WindowStyle Hidden -Wait -PassThru -ArgumentList "--headless tests/scripts/instruction-camera.cmd --out-dir $folder --dump-state .build/out/camera-proof.json"
    if ($run.ExitCode -ne 0) { throw 'Camera replay failed' }
    $hash = (Get-FileHash "$folder/before.pdf").Hash
    foreach ($name in 'pending','undone') {
        if ((Get-FileHash "$folder/$name.pdf").Hash -ne $hash) { throw "Camera mismatch after $name" }
    }
    if ((Get-FileHash "$folder/committed.pdf").Hash -eq $hash) { throw 'Saved framing did not change' }
    Add-Type -AssemblyName System.Drawing
    function Export-ProofCrop($Source,$Name,$X,$Y,$W,$H) {
        $bitmap = [System.Drawing.Bitmap]::FromFile((Resolve-Path ".build/out/$Source.png").Path)
        try {
            $crop = $bitmap.Clone([System.Drawing.Rectangle]::new($X,$Y,$W,$H),$bitmap.PixelFormat)
            try { $crop.Save("$PWD/.build/out/$Name.png",[System.Drawing.Imaging.ImageFormat]::Png) }
            finally { $crop.Dispose() }
        } finally { $bitmap.Dispose() }
    }
    Export-ProofCrop 'reverse/proof-1-150' 'sheet-a' 0 0 315 350
    Export-ProofCrop 'reverse/proof-2-150' 'sheet-b-a' 0 0 310 950
    Export-ProofCrop 'reverse/proof-2-150' 'route-page' 1320 300 1040 880
    Export-ProofCrop 'route-finished' 'pulley-detail' 275 220 440 550
    Export-ProofCrop 'route-snap' 'snap-detail' 280 220 420 540
    Export-ProofCrop 'contact-proof-1-600' 'contact-detail' 2700 900 920 920
    Export-ProofCrop 'contact-600' 'contact-png-detail' 2700 900 920 920
    # Show where AO changed the image. Compare the real captures separately.
    $off = [System.Drawing.Bitmap]::FromFile((Resolve-Path '.build/out/joint-off.png').Path)
    $on = [System.Drawing.Bitmap]::FromFile((Resolve-Path '.build/out/joint-on.png').Path)
    $delta = [System.Drawing.Bitmap]::new($on.Width,$on.Height)
    try {
        for ($y=0; $y -lt $on.Height; $y++) {
            for ($x=0; $x -lt $on.Width; $x++) {
                $a = $off.GetPixel($x,$y)
                $b = $on.GetPixel($x,$y)
                if ($a.A -ne $b.A) { throw "AO modified alpha at $x, $y" }
                $d = [math]::Min(255,8*[math]::Abs([int]$a.R-$b.R))
                $delta.SetPixel($x,$y,[System.Drawing.Color]::FromArgb($d,$d,$d))
            }
        }
        $delta.Save("$PWD/.build/out/joint-delta.png",[System.Drawing.Imaging.ImageFormat]::Png)
    } finally { $off.Dispose(); $on.Dispose(); $delta.Dispose() }
    Write-Output 'Standalone page and camera comparisons passed.'
    return
}
Add-Type -AssemblyName System.Runtime.WindowsRuntime
[void][Windows.Storage.StorageFile,Windows.Storage,ContentType=WindowsRuntime]
[void][Windows.Data.Pdf.PdfDocument,Windows.Data.Pdf,ContentType=WindowsRuntime]
[void][Windows.Storage.Streams.InMemoryRandomAccessStream,Windows.Storage.Streams,ContentType=WindowsRuntime]
function Wait-PdfResult($Operation,[type]$Type) {
    $method = [System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
        $_.Name -eq 'AsTask' -and $_.IsGenericMethod -and $_.GetParameters().Length -eq 1 -and
        $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1'
    } | Select-Object -First 1
    $method.MakeGenericMethod($Type).Invoke($null,@($Operation)).GetAwaiter().GetResult()
}
$file = Wait-PdfResult ([Windows.Storage.StorageFile]::GetFileFromPathAsync((Resolve-Path $Document).Path)) ([Windows.Storage.StorageFile])
$pdf = Wait-PdfResult ([Windows.Data.Pdf.PdfDocument]::LoadFromFileAsync($file)) ([Windows.Data.Pdf.PdfDocument])
for ($i=0; $i -lt $pdf.PageCount; $i++) {
    $page = $pdf.GetPage($i)
    $stream = [Windows.Storage.Streams.InMemoryRandomAccessStream]::new()
    $options = [Windows.Data.Pdf.PdfPageRenderOptions]::new()
    $options.DestinationWidth = [math]::Round($page.Size.Width*$Dpi/96)
    $options.DestinationHeight = [math]::Round($page.Size.Height*$Dpi/96)
    $action = $page.RenderToStreamAsync($stream,$options)
    ([System.WindowsRuntimeSystemExtensions].GetMethod("AsTask",[type[]]@([Windows.Foundation.IAsyncAction,Windows.Foundation,ContentType=WindowsRuntime]))).Invoke($null,@($action)).GetAwaiter().GetResult() | Out-Null
    $stream.Seek(0)
    $path = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath("$Prefix-$($i+1)-$Dpi.png")
    $output = [IO.File]::Create($path)
    try { [IO.WindowsRuntimeStreamExtensions]::AsStreamForRead($stream).CopyTo($output) }
    finally { $output.Dispose(); $page.Dispose(); $stream.Dispose() }
    Write-Output $path
}

# Make the image a box: temporary files and Windows Update's download cache gone, the component
# store compacted, the free space consolidated and zeroed so the box compresses small.
$ErrorActionPreference = "Continue"

# setup.ps1's progress markers.
Get-ChildItem C:\Users\Public\Desktop\* -Include setup-*, L-*.txt, W-*.txt, N-*.txt, I-*.txt, B-*.txt, U-*.txt, T?-*.txt, P-*.txt, A-*.txt, E??-*.txt -Name -ErrorAction SilentlyContinue |
  ForEach-Object { Remove-Item (Join-Path C:\Users\Public\Desktop $_) }

Stop-Service wuauserv -Force -ErrorAction SilentlyContinue
Remove-Item -Recurse -Force C:\Windows\SoftwareDistribution\Download\* -ErrorAction SilentlyContinue
Remove-Item -Recurse -Force "$env:TEMP\*", C:\Windows\Temp\* -ErrorAction SilentlyContinue
Dism.exe /Online /Cleanup-Image /StartComponentCleanup /ResetBase /Quiet

Optimize-Volume -DriveLetter C -Defrag -ErrorAction SilentlyContinue

# Zero the free space: a file of zeros filling the disk, then removed.
$path = "C:\zero.tmp"
$volume = Get-Volume -DriveLetter C
$size = $volume.SizeRemaining - 512MB
if ($size -gt 0) {
  $zeros = New-Object byte[] (64MB)
  $stream = [System.IO.File]::OpenWrite($path)
  try {
    for ($written = 0; $written -lt $size; $written += $zeros.Length) { $stream.Write($zeros, 0, $zeros.Length) }
  } finally {
    $stream.Close()
  }
  Remove-Item $path -Force
}
exit 0

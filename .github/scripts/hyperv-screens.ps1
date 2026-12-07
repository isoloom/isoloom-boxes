# A screenshot of every running Hyper-V VM, as <directory>/<stamp>-<vm>.png: Hyper-V's thumbnail
# of the VM's screen (Msvm_VirtualSystemManagementService.GetVirtualSystemThumbnailImage, 16-bit
# RGB565). Called by screens.sh on a Windows runner; a VM that can't be captured is skipped.
#
#   hyperv-screens.ps1 -Directory <directory> -Stamp <HHMM>
param(
  [Parameter(Mandatory)][string]$Directory,
  [Parameter(Mandatory)][string]$Stamp
)
$ErrorActionPreference = "Stop"
Add-Type -AssemblyName System.Drawing
$namespace = "root\virtualization\v2"
$width = 1024
$height = 768
$service = Get-CimInstance -Namespace $namespace -ClassName Msvm_VirtualSystemManagementService

foreach ($vm in Get-VM | Where-Object State -eq "Running") {
  try {
    $settings = Get-CimInstance -Namespace $namespace -ClassName Msvm_VirtualSystemSettingData `
      -Filter "ConfigurationID='$($vm.Id)' AND VirtualSystemType='Microsoft:Hyper-V:System:Realized'"
    $result = Invoke-CimMethod -InputObject $service -MethodName GetVirtualSystemThumbnailImage -Arguments @{
      TargetSystem = $settings
      WidthPixels  = [uint16]$width
      HeightPixels = [uint16]$height
    }
    if ($result.ReturnValue -ne 0) { throw "GetVirtualSystemThumbnailImage returned $($result.ReturnValue)" }
    $bitmap = New-Object System.Drawing.Bitmap($width, $height, [System.Drawing.Imaging.PixelFormat]::Format16bppRgb565)
    try {
      $rect = New-Object System.Drawing.Rectangle(0, 0, $width, $height)
      $data = $bitmap.LockBits($rect, [System.Drawing.Imaging.ImageLockMode]::WriteOnly, $bitmap.PixelFormat)
      # Row by row: the bitmap's rows may be padded, the thumbnail's aren't.
      for ($row = 0; $row -lt $height; $row++) {
        [System.Runtime.InteropServices.Marshal]::Copy($result.ImageData, $row * $width * 2,
          [IntPtr]::Add($data.Scan0, $row * $data.Stride), $width * 2)
      }
      $bitmap.UnlockBits($data)
      $name = $vm.Name -replace "[^A-Za-z0-9.-]", "_"
      $bitmap.Save((Join-Path $Directory "$Stamp-$name.png"), [System.Drawing.Imaging.ImageFormat]::Png)
    } finally {
      $bitmap.Dispose()
    }
  } catch {
    Write-Warning "no screenshot of $($vm.Name): $_"
  }
}

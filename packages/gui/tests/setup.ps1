# Runs a setup with its windows and takes pictures of the screen.
param([string]$Setup, [string]$Pictures)
Add-Type -AssemblyName System.Drawing, System.Windows.Forms
New-Item -ItemType Directory -Force $Pictures | Out-Null
$screen = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
Start-Process $Setup
for ($i = 1; $i -le 8; $i++) {
    Start-Sleep -Milliseconds 120
    $picture = New-Object System.Drawing.Bitmap $screen.Width, $screen.Height
    $area = [System.Drawing.Graphics]::FromImage($picture)
    $area.CopyFromScreen($screen.Location, [System.Drawing.Point]::Empty, $screen.Size)
    $picture.Save("$Pictures/setup-$i.png")
}

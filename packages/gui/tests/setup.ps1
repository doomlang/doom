# Runs a setup while something still uses the program, takes pictures of what it
# shows, and lets it finish.
param([string]$Setup, [string]$Program, [string]$Pictures)
Add-Type -AssemblyName System.Drawing, System.Windows.Forms
New-Item -ItemType Directory -Force $Pictures | Out-Null
function Save-Screen($name) {
    $area = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
    $picture = New-Object System.Drawing.Bitmap $area.Width, $area.Height
    [System.Drawing.Graphics]::FromImage($picture).CopyFromScreen($area.Location, [System.Drawing.Point]::Empty, $area.Size)
    $picture.Save("$Pictures/$name.png")
}
Start-Process $Setup -ArgumentList '/S' -Wait
$used = [System.IO.File]::Open($Program, 'Open', 'Read', 'Read')
# The window of the machine that runs this would be in front of everything.
(New-Object -ComObject Shell.Application).MinimizeAll()
Start-Process $Setup
Start-Sleep -Milliseconds 1800
Save-Screen 'setup'
Start-Sleep -Seconds 3
Save-Screen 'setup-again'
$used.Close()
$null = (New-Object -ComObject WScript.Shell).AppActivate('Sample')
Start-Sleep -Milliseconds 300
[System.Windows.Forms.SendKeys]::SendWait('{ENTER}')

# Uses the examples like a person would, and keeps pictures of the screen. Run it
# in packages/gui with the paths of the built examples.
param([string]$Editor, [string]$Progress, [string]$Reminder, [string]$Pictures = "pictures")
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
New-Item -ItemType Directory -Force $Pictures | Out-Null
$saved = Join-Path (Resolve-Path $Pictures) "saved.txt"

function Save-Screen($name) {
    $area = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
    $picture = New-Object System.Drawing.Bitmap $area.Width, $area.Height
    [System.Drawing.Graphics]::FromImage($picture).CopyFromScreen($area.Location, [System.Drawing.Point]::Empty, $area.Size)
    $picture.Save((Join-Path (Resolve-Path $Pictures) "$name.png"))
}
function Send-Keys($keys) {
    [System.Windows.Forms.SendKeys]::SendWait($keys)
    Start-Sleep 2
}

$running = Start-Process $Editor -PassThru
Start-Sleep 8
Send-Keys "hello world"
Save-Screen "text"
Send-Keys "%{F4}"
Save-Screen "question"
Send-Keys "{ESC}"
Send-Keys "^+s"
Save-Screen "dialog"
Send-Keys $saved
Send-Keys "{ENTER}"
Save-Screen "saved"
Send-Keys "%{F4}"
if (-not $running.HasExited) { $running.Kill(); throw "the editor did not close" }
if ((Get-Content $saved) -ne "hello world") { throw "the file is wrong" }

$running = Start-Process $Progress -PassThru
Start-Sleep 6
# Past the buttons of the title bar.
Send-Keys "{TAB}{TAB}{TAB} "
Save-Screen "progress"
$running.Kill()

$running = Start-Process $Reminder -PassThru
Start-Sleep 6
Send-Keys "tea & cake{TAB}^a1{ENTER}"
Save-Screen "notification"
# Closing hides the window, and a second start brings it back.
Send-Keys "%{F4}"
$running.Refresh()
if ($running.HasExited) { throw "the reminder ended with its window" }
if ($running.MainWindowHandle -ne 0) { throw "the reminder is still visible" }
$second = Start-Process $Reminder -PassThru
if (-not $second.WaitForExit(5000)) { $second.Kill(); throw "the reminder runs twice" }
Start-Sleep 2
Save-Screen "reminder"
$running.Kill()

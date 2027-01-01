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
Add-Type -Namespace Desktop -Name Front -MemberDefinition @"
[DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
[DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetWindowText(IntPtr window, System.Text.StringBuilder text, int size);
public static string Title() {
    var text = new System.Text.StringBuilder(256);
    GetWindowText(GetForegroundWindow(), text, text.Capacity);
    return text.ToString();
}
"@
# Dialogs of the system take a while when nobody opened one before.
function Wait-Window($title) {
    for ($n = 0; $n -lt 60 -and [Desktop.Front]::Title() -notlike $title; $n++) { Start-Sleep -Milliseconds 500 }
    if ([Desktop.Front]::Title() -notlike $title) { throw "no window called '$title'" }
    Start-Sleep 2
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
Wait-Window "Save As"
Save-Screen "dialog"
Send-Keys $saved
Send-Keys "{ENTER}"
Wait-Window "*Editor"
Save-Screen "saved"
Send-Keys "%{F4}"
if (-not $running.WaitForExit(10000)) { $running.Kill(); throw "the editor did not close" }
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

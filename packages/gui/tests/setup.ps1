# Runs a setup while something still uses the program, takes pictures of what it
# shows, and lets it finish.
param([string]$Setup, [string]$Program, [string]$Pictures)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing, System.Windows.Forms
Add-Type -Namespace Native -Name Windows -MemberDefinition @'
[DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern IntPtr FindWindowW(string kind, string title);
[DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr window, IntPtr after, int x, int y, int width, int height, uint flags);
[DllImport("user32.dll")] public static extern bool PostMessageW(IntPtr window, uint message, IntPtr first, IntPtr second);
'@
New-Item -ItemType Directory -Force $Pictures | Out-Null

# Other windows of the machine can be in front, so wait for this one and lift it.
function Find-Window($kind) {
    for ($i = 0; $i -lt 100; $i++) {
        $window = [Native.Windows]::FindWindowW($kind, 'Sample')
        if ($window -ne [IntPtr]::Zero) {
            $null = [Native.Windows]::SetWindowPos($window, [IntPtr](-1), 0, 0, 0, 0, 0x43)
            Start-Sleep -Milliseconds 300
            return $window
        }
        Start-Sleep -Milliseconds 100
    }
    throw "the setup did not show the window $kind"
}

function Save-Screen($name) {
    $area = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
    $picture = New-Object System.Drawing.Bitmap $area.Width, $area.Height
    [System.Drawing.Graphics]::FromImage($picture).CopyFromScreen($area.Location, [System.Drawing.Point]::Empty, $area.Size)
    $picture.Save("$Pictures/$name.png")
}

Start-Process $Setup -ArgumentList '/S' -Wait
$used = [System.IO.File]::Open($Program, 'Open', 'Read', 'Read')
Start-Process $Setup
$null = Find-Window 'DoomSetup'
Save-Screen 'setup'
$question = Find-Window '#32770'
Save-Screen 'setup-again'
$used.Close()
# The button "Retry"
$null = [Native.Windows]::PostMessageW($question, 0x111, [IntPtr]4, [IntPtr]::Zero)

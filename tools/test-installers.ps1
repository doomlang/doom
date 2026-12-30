# Installs, updates, and removes a made-up release with the installers for
# Windows. It changes the search path of the user for a moment.
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot
$work = Join-Path ([IO.Path]::GetTempPath()) ("doom-installers-" + [Guid]::NewGuid())
New-Item -ItemType Directory -Path $work | Out-Null

function Assert($condition, $message) { if (-not $condition) { throw "failed: $message" } }

# A program that answers any command, compiled with what Windows brings.
$compiler = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
foreach ($version in '1.0.0', '2.0.0') {
    $name = "doom-$version-x86_64-windows"
    $place = Join-Path $work "releases\v$version"
    $source = Join-Path $work "source\$name"
    New-Item -ItemType Directory -Force -Path "$source\bin", $place | Out-Null
    Set-Content "$work\doom.cs" "class P { static void Main() { System.Console.WriteLine(`"doom $version`"); } }"
    & $compiler /nologo "/out:$source\bin\doom.exe" "$work\doom.cs"
    Set-Content "$source\only-$version.txt" $version
    Compress-Archive -Path $source -DestinationPath "$place\$name.zip"
    "$((Get-FileHash "$place\$name.zip").Hash.ToLower())  $name.zip" | Set-Content "$place\$name.zip.sha256"
}

$server = Start-Job -ArgumentList $work {
    param($work)
    $listener = New-Object Net.HttpListener
    $listener.Prefixes.Add('http://127.0.0.1:8437/')
    $listener.Start()
    while ($true) {
        $context = $listener.GetContext()
        $reply = $context.Response
        $path = $context.Request.Url.AbsolutePath
        $file = Join-Path $work ($path -replace '^/download', 'releases')
        if ($path -eq '/latest') {
            $reply.Redirect('http://127.0.0.1:8437/tag/v2.0.0')
        } elseif ($path -like '/download/*' -and (Test-Path $file)) {
            $bytes = [IO.File]::ReadAllBytes($file)
            $reply.OutputStream.Write($bytes, 0, $bytes.Length)
        } elseif ($path -ne '/tag/v2.0.0') {
            $reply.StatusCode = 404
        }
        $reply.Close()
    }
}

$before = [Environment]::GetEnvironmentVariable('Path', 'User')
try {
    $env:DOOM_DOWNLOADS = 'http://127.0.0.1:8437'
    $env:DOOM_INSTALL = Join-Path $work 'doom here'
    for ($i = 0; $i -lt 50; $i++) {
        try { Invoke-WebRequest -UseBasicParsing "$env:DOOM_DOWNLOADS/tag/v2.0.0" | Out-Null; break } catch { Start-Sleep -Milliseconds 200 }
    }
    $install = Get-Content -Raw "$root\installers\install.ps1"
    $uninstall = Get-Content -Raw "$root\installers\uninstall.ps1"
    $program = "$env:DOOM_INSTALL\bin\doom.exe"

    $env:DOOM_VERSION = '1.0.0'
    Invoke-Expression $install
    Assert ((& $program) -eq 'doom 1.0.0') 'the first version runs'
    Set-Content "$env:DOOM_INSTALL\mine.txt" 'mine'
    $env:DOOM_VERSION = $null
    Invoke-Expression $install
    Assert ((& $program) -eq 'doom 2.0.0') 'the update runs'
    Assert (-not (Test-Path "$env:DOOM_INSTALL\only-1.0.0.txt")) 'old files are gone'
    $path = [Environment]::GetEnvironmentVariable('Path', 'User') -split ';'
    Assert (@($path | Where-Object { $_ -eq "$env:DOOM_INSTALL\bin" }).Count -eq 1) 'the search path has it once'

    $env:DOOM_VERSION = '9.9.9'
    $failure = $null
    try { Invoke-Expression $install } catch { $failure = "$_" }
    Assert ($failure -like 'cannot download DOOM 9.9.9*') 'a missing version is an error'

    Invoke-Expression $uninstall
    Assert (-not (Test-Path $program)) 'the program is gone'
    Assert ((Get-Content "$env:DOOM_INSTALL\mine.txt") -eq 'mine') 'other files stay'
    $path = [Environment]::GetEnvironmentVariable('Path', 'User') -split ';'
    Assert ($path -notcontains "$env:DOOM_INSTALL\bin") 'the search path is clean'
    Write-Host 'installers: ok'
} finally {
    [Environment]::SetEnvironmentVariable('Path', $before, 'User')
    Stop-Job $server
    Remove-Job $server -Force
    Remove-Item -Recurse -Force $work -ErrorAction SilentlyContinue
}

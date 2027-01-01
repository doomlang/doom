# Install DOOM on Windows:
#
#   irm https://doom-lang.org/install.ps1 | iex
#
# Set these before to change what happens:
#   $env:DOOM_VERSION    install this version instead of the latest one
#   $env:DOOM_INSTALL    install here instead of %LOCALAPPDATA%\doom
#   $env:DOOM_NO_PATH    do not change the search path of the user
#   $env:DOOM_DOWNLOADS  the address of the releases, for mirrors

# A function, so that nothing runs before the whole script has arrived and
# settings do not leak into the session.
function Install-Doom {
    $ErrorActionPreference = 'Stop'
    $ProgressPreference = 'SilentlyContinue'
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

    $downloads = if ($env:DOOM_DOWNLOADS) { $env:DOOM_DOWNLOADS } else { 'https://github.com/doomlang/doom/releases' }
    $directory = if ($env:DOOM_INSTALL) { $env:DOOM_INSTALL } else { Join-Path $env:LOCALAPPDATA 'doom' }
    $directory = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($directory)
    $record = Join-Path $directory 'installed'

    if (-not [Environment]::Is64BitOperatingSystem) { throw 'DOOM needs a 64-bit version of Windows' }
    # Windows on ARM runs programs for x86_64 too.
    $machine = 'x86_64'

    # The address of the latest release ends with its tag.
    $version = $env:DOOM_VERSION
    if (-not $version) {
        $request = [Net.WebRequest]::Create("$downloads/latest")
        $request.UserAgent = 'doom-installer'
        $response = $request.GetResponse()
        $place = $response.ResponseUri.AbsoluteUri
        $response.Close()
        if ($place -notmatch '/tag/([^/]+)$') { throw "cannot find the latest release at $downloads" }
        $version = $Matches[1]
    }
    $version = $version -replace '^v', ''
    if ($version -notmatch '^[0-9A-Za-z.+-]+$') { throw "'$version' is not a version" }

    # Only an earlier installation is replaced, never files of the user.
    if ((Test-Path -LiteralPath $directory) -and -not (Test-Path -LiteralPath $record) -and (Get-ChildItem -LiteralPath $directory -Force | Select-Object -First 1)) {
        throw "$directory has other files in it, choose another directory with DOOM_INSTALL"
    }

    $name = "doom-$version-$machine-windows"
    $work = Join-Path ([IO.Path]::GetTempPath()) ("doom-" + [Guid]::NewGuid())
    New-Item -ItemType Directory -Path $work | Out-Null
    try {
        Write-Host "Downloading DOOM $version for Windows on $machine"
        $archive = Join-Path $work "$name.zip"
        try {
            Invoke-WebRequest -UseBasicParsing -Uri "$downloads/download/v$version/$name.zip" -OutFile $archive
            Invoke-WebRequest -UseBasicParsing -Uri "$downloads/download/v$version/$name.zip.sha256" -OutFile "$archive.sha256"
        } catch {
            throw "cannot download DOOM $version for Windows from ${downloads}: $_"
        }
        $expected = ((Get-Content -LiteralPath "$archive.sha256" -Raw).Trim() -split '\s+')[0]
        $actual = (Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash
        if ($expected -ne $actual) { throw "the download is damaged: its checksum is $actual instead of $expected" }
        Expand-Archive -LiteralPath $archive -DestinationPath $work
        $source = Join-Path $work $name
        & (Join-Path $source 'bin\doom.exe') version | Out-Null
        if ($LASTEXITCODE -ne 0) { throw 'the program does not run on this system' }

        # `installed` lists what belongs to DOOM, for updates and the
        # uninstaller.
        New-Item -ItemType Directory -Force -Path $directory | Out-Null
        if (Test-Path -LiteralPath $record) {
            foreach ($part in Get-Content -LiteralPath $record) {
                if ($part -match '^[^\\/:]+$' -and $part -notin '.', '..') {
                    Remove-Item -LiteralPath (Join-Path $directory $part) -Recurse -Force -ErrorAction SilentlyContinue
                }
            }
        }
        $parts = @(Get-ChildItem -LiteralPath $source -Force)
        Set-Content -LiteralPath $record -Value $parts.Name -Encoding ASCII
        foreach ($part in $parts) { Move-Item -LiteralPath $part.FullName -Destination $directory -Force }
    } finally {
        Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
    }

    $bin = Join-Path $directory 'bin'
    if (-not $env:DOOM_NO_PATH) {
        # The raw value keeps references like %USERPROFILE% as they are.
        $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey('Environment', $true)
        $path = [string]$key.GetValue('Path', '', 'DoNotExpandEnvironmentNames')
        if (($path -split ';') -notcontains $bin) {
            $key.SetValue('Path', (@($bin) + @($path -split ';' | Where-Object { $_ }) -join ';'), 'ExpandString')
            # Setting any variable tells other programs to read the new path.
            [Environment]::SetEnvironmentVariable('DOOM_INSTALLER', $null, 'User')
            Write-Host "Added $bin to the search path"
        }
        $key.Close()
        if (($env:Path -split ';') -notcontains $bin) { $env:Path = "$bin;$env:Path" }
    }

    Write-Host "Installed DOOM $version in $directory"
    $compiler = if ($env:DOOM_CC) { ($env:DOOM_CC -split ' ')[0] } else { 'clang' }
    if (-not (Get-Command $compiler -ErrorAction SilentlyContinue)) {
        Write-Host ''
        if (Test-Path "$directory/lib/doom/prebuilt") {
            Write-Host 'Optimized programs and C code need a C compiler. To get Clang, run this and open a new terminal:'
        } else {
            Write-Host 'DOOM needs a C compiler to build programs. Install Clang and open a new terminal:'
        }
        Write-Host '  winget install MartinStorsjo.LLVM-MinGW.UCRT'
    }
    Write-Host ''
    Write-Host 'Start with:'
    Write-Host '  doom init hello; cd hello; doom run'
}

Install-Doom

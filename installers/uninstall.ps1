# Remove DOOM from Windows:
#
#   irm https://doom-lang.org/uninstall.ps1 | iex
#
# Set these before to change what happens:
#   $env:DOOM_INSTALL        where DOOM is, %LOCALAPPDATA%\doom unless set
#   $env:DOOM_UNINSTALL_ALL  also remove downloaded packages, finished builds,
#                            and the logins to registries

function Uninstall-Doom {
    $ErrorActionPreference = 'Stop'
    $directory = if ($env:DOOM_INSTALL) { $env:DOOM_INSTALL } else { Join-Path $env:LOCALAPPDATA 'doom' }
    $directory = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($directory)
    $record = Join-Path $directory 'installed'
    if (-not (Test-Path -LiteralPath $record)) {
        throw "there is no installation in $directory, choose the directory with DOOM_INSTALL"
    }

    # Only what the installer wrote goes away.
    foreach ($part in Get-Content -LiteralPath $record) {
        if ($part -match '^[^\\/:]+$' -and $part -notin '.', '..') {
            $path = Join-Path $directory $part
            if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Recurse -Force }
        }
    }
    # An upgrade can leave the program that ran it.
    Get-ChildItem -LiteralPath $directory -Force | Where-Object { $_.Name -match '^\.(upgrade|replaced)-' } | Remove-Item -Recurse -Force
    Remove-Item -LiteralPath $record -Force
    if (Get-ChildItem -LiteralPath $directory -Force | Select-Object -First 1) {
        Write-Host "Kept $directory, because it has other files in it"
    } else {
        Remove-Item -LiteralPath $directory -Force
    }

    $bin = Join-Path $directory 'bin'
    $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey('Environment', $true)
    $path = [string]$key.GetValue('Path', '', 'DoNotExpandEnvironmentNames')
    if (($path -split ';') -contains $bin) {
        $key.SetValue('Path', (@($path -split ';' | Where-Object { $_ -and $_ -ne $bin }) -join ';'), 'ExpandString')
        [Environment]::SetEnvironmentVariable('DOOM_INSTALLER', $null, 'User')
        Write-Host "Removed $bin from the search path"
    }
    $key.Close()
    $env:Path = (@($env:Path -split ';' | Where-Object { $_ -and $_ -ne $bin }) -join ';')

    # The same places as in the program, which follow HOME when it is set.
    $cache = if ($env:DOOM_CACHE) { $env:DOOM_CACHE } elseif ($env:HOME) { "$env:HOME\.cache\doom" } else { "$env:LOCALAPPDATA\.cache\doom" }
    $config = if ($env:HOME) { "$env:HOME\.config\doom" } else { "$env:APPDATA\.config\doom" }
    if ($env:DOOM_UNINSTALL_ALL) {
        foreach ($path in $cache, $config) {
            if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Recurse -Force }
        }
        Write-Host 'Removed downloads, builds, and logins'
    } else {
        Write-Host "Kept $cache and $config, set DOOM_UNINSTALL_ALL to remove them"
    }
    Write-Host "Removed DOOM from $directory"
}

Uninstall-Doom

# What the three scripts share.
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
$env:WSL_UTF8 = '1'

$Kit = Split-Path $PSScriptRoot
$Folder = if ($env:REINERS_INSTALLER_FOLDER) { $env:REINERS_INSTALLER_FOLDER } else { Join-Path $env:LOCALAPPDATA 'ReinersMusicInstaller' }
$Linux = if ($env:REINERS_INSTALLER_LINUX) { $env:REINERS_INSTALLER_LINUX } else { 'ReinersMusic' }
$Wsl = Join-Path $env:ProgramFiles 'WSL\wsl.exe'
$Repo = 'youssef1timoumi/reiners-music'

function Show-Title($text) {
    $Host.UI.RawUI.WindowTitle = "Reiner's Music for iPhone"
    Write-Host ''
    Write-Host "  Reiner's Music for iPhone" -ForegroundColor Yellow
    Write-Host "  $text"
    Write-Host ''
}
function Show-Step($text) { Write-Host "  > $text" -ForegroundColor Cyan }
function Show-Good($text) { Write-Host "    OK  $text" -ForegroundColor Green }
function Show-Text($text) { Write-Host "    $text" }

function Wait-Close {
    Write-Host ''
    if (-not $env:REINERS_INSTALLER_TEST) { Read-Host '  Press Enter to close this window' | Out-Null }
}
# Says what's wrong and what to do, and ends the script.
function Stop-Here([string[]]$lines) {
    Write-Host ''
    Write-Host "  STOPPED: $($lines[0])" -ForegroundColor Red
    foreach ($line in ($lines | Select-Object -Skip 1)) { Write-Host "  $line" }
    Wait-Close
    exit 1
}
# Whatever goes wrong that wasn't thought of is shown, not a window that closes by itself:
# each script's trap calls this.
function Stop-Unknown($problem) {
    Write-Host ''
    Write-Host '  Something went wrong. Take a photo of this window and send it to Reiner:' -ForegroundColor Red
    Write-Host "  $($problem.Exception.Message)"
    Write-Host "  $(Split-Path $problem.InvocationInfo.ScriptName -Leaf), line $($problem.InvocationInfo.ScriptLineNumber)"
    Wait-Close
    exit 1
}

function Test-Unpacked {
    foreach ($part in 'tools\linux.tar.gz', 'app\version.txt', 'scripts\phone.sh') {
        if (-not (Test-Path (Join-Path $Kit $part))) {
            Stop-Here "Some files are missing ($part).", 'Did you open this from inside the zip? Right-click the zip, choose "Extract All", and open the', 'script from the folder that makes.'
        }
    }
}

# Runs phone.sh in the installer's Linux. Started in $Folder, no path has to be passed.
function Invoke-Linux([string]$what, [string]$user = $(if ($env:REINERS_INSTALLER_USER) { $env:REINERS_INSTALLER_USER } else { 'phone' })) {
    Push-Location $Folder
    $before = $ErrorActionPreference
    # Windows PowerShell takes a program's messages for errors.
    $ErrorActionPreference = 'Continue'
    try { & $Wsl -d $Linux -u $user -- bash ./phone.sh $what } finally { $ErrorActionPreference = $before; Pop-Location }
}
function Test-Linux([string]$what) {
    Invoke-Linux $what 2>$null | Out-Null
    return $LASTEXITCODE -eq 0
}
function Test-Installed {
    if (-not (Test-Path $Wsl) -or -not (Test-Path (Join-Path $Folder 'relay.exe'))) { return $false }
    $names = & $Wsl --list --quiet
    if (@($names | ForEach-Object { "$_".Trim() }) -notcontains $Linux) { return $false }
    Copy-Item (Join-Path $PSScriptRoot 'phone.sh') $Folder -Force
    return (Test-Linux 'ready')
}

# Apple's program that talks to iPhones listens here once it runs.
function Test-AppleDriver {
    $tcp = New-Object Net.Sockets.TcpClient
    try { return $tcp.ConnectAsync('127.0.0.1', 27015).Wait(1500) -and $tcp.Connected } catch { return $false } finally { $tcp.Close() }
}
function Start-AppleDriver {
    if (Test-AppleDriver) { return $true }
    $app = Get-StartApps | Where-Object { $_.Name -in 'Apple Devices', 'iTunes' } | Select-Object -First 1
    if (-not $app) { return $false }
    Show-Text "Opening $($app.Name): leave it open."
    Start-Process explorer.exe "shell:AppsFolder\$($app.AppID)"
    foreach ($i in 1..30) { if (Test-AppleDriver) { return $true }; Start-Sleep 1 }
    return $false
}

# A file from GitHub, kept only if it's the one GitHub says it is.
function Save-Asset($asset, [string]$to) {
    if ("$($asset.digest)" -notmatch '^sha256:([0-9a-f]{64})$') { throw "GitHub gave no checksum for $($asset.name)." }
    $want = $Matches[1]
    $part = "$to.part"
    & "$env:SystemRoot\System32\curl.exe" -fL --retry 3 --progress-bar -o $part $asset.browser_download_url
    if ($LASTEXITCODE -ne 0) { throw "The download of $($asset.name) stopped. Check the internet and try again." }
    if ((Get-FileHash $part -Algorithm SHA256).Hash -ne $want) { Remove-Item $part; throw "$($asset.name) didn't arrive whole. Try again." }
    Move-Item $part $to -Force
}
function Get-AppVersion { (Get-Content (Join-Path $Kit 'app\version.txt') -TotalCount 1).Trim() }

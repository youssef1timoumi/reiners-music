# Each week: puts the app on the iPhone plugged in, or renews it.
. "$PSScriptRoot\common.ps1"
trap { Stop-Unknown $_ }
Show-Title "Install on iPhone (version $(if (Test-Path "$PSScriptRoot\..\app\version.txt") { Get-AppVersion }))"
Test-Unpacked
$ipa = Join-Path $Kit 'app\Reiners-Music.ipa'
if (-not (Test-Path $ipa)) { Stop-Here "The app isn't in the app folder.", 'Open "2 - Check for updates" to download it.' }

Show-Step 'Checking the tools'
if (-not (Test-Installed)) { Stop-Here 'This computer is not set up yet.', 'Open "1 - Set up" first.' }
if (-not (Test-Linux 'signed-in')) { Stop-Here "You aren't signed in with an Apple account.", 'Open "1 - Set up" to sign in.' }
if (-not (Start-AppleDriver)) { Stop-Here "Apple's iPhone driver isn't running.", 'Restart the computer. If it still says this, open "1 - Set up" again.' }
Show-Good 'The tools are ready'

Show-Step 'Looking for the iPhone'
$told = $false
$until = (Get-Date).AddMinutes(5)
while (-not (Test-Linux 'iphone')) {
    if (-not $told) {
        Show-Text 'Plug the iPhone in with its cable and unlock it.'
        Show-Text 'If it asks "Trust This Computer?", tap Trust and type its passcode.'
        $told = $true
    }
    if ($env:REINERS_INSTALLER_TEST -or (Get-Date) -gt $until) { Stop-Here "The iPhone wasn't found.", 'Try another cable or another USB port: some cables only charge. Then open this again.' }
    Start-Sleep 2
}
Show-Good 'The iPhone is here'

Show-Step 'Installing. Keep the iPhone plugged in and unlocked'
Show-Text "If Reiner's Music is open on the iPhone, close it now (swipe it away)."
Show-Text 'If it asks "Continue?" about a certificate, type y and press Enter.'
Write-Host ''
Copy-Item $ipa (Join-Path $Folder 'app.ipa') -Force
Invoke-Linux 'install'
$code = $LASTEXITCODE
Remove-Item (Join-Path $Folder 'app.ipa') -ErrorAction SilentlyContinue
$logFile = Join-Path $Folder 'install.log'
$log = if (Test-Path $logFile) { Get-Content $logFile -Raw } else { '' }
Write-Host ''

if ($code -ne 0 -or $log -notmatch 'Successfully installed') {
    $why = switch -Regex ($log) {
        'maximum number of (installed )?apps|MaximumNumberOfApps|ApplicationVerificationFailed.*free' { 'A free Apple account can have 3 such apps on an iPhone at once. Delete one of the others and try again.'; break }
        'maximum App ID|App ID limit|maximum number of.*App ID' { 'Apple allows 10 new apps a week with a free account. Try again in a few days.'; break }
        'session|expired|Unauthorized|401|authenticat|sign.?in' { 'Apple wants you to sign in again. Open "1 - Set up", type y, and sign in.'; break }
        'DeviceOSVersionTooLow|MinimumOSVersion' { 'This iPhone needs iOS 17 or newer: update it in Settings, General, Software Update.'; break }
        'network|connection|timed out|resolve|offline' { 'The internet stopped for a moment. Try again.'; break }
        default { 'Close the app on the iPhone, unplug it, plug it in again, unlock it, and open this again.' }
    }
    Stop-Here "The app wasn't installed.", $why, 'If it happens again, send Reiner this file:', $logFile
}

$end = (Get-Date).AddDays(7)
$day = $end.ToString('dddd, MMMM d', [Globalization.CultureInfo]'en-US')
Set-Content (Join-Path $Folder 'installed.txt') "$(Get-AppVersion)`r`n$($end.ToString('s'))" -Encoding ascii
Write-Host "  DONE. Reiner's Music is on the iPhone." -ForegroundColor Green
Write-Host ''
Write-Host "  It works until $day. Before then, plug in the iPhone and open this again:" -ForegroundColor Yellow
Write-Host "  your downloads stay. If you're late, the app only stops opening until you do." -ForegroundColor Yellow
Write-Host ''
Write-Host '  THE FIRST TIME ONLY, on the iPhone:'
Write-Host '   1. Settings > General > VPN & Device Management > your email > Trust'
Write-Host '   2. Settings > Privacy & Security > Developer Mode > on, then restart the iPhone'
Write-Host "   3. After the restart, unlock it and tap Turn On. Then open Reiner's Music."
Wait-Close

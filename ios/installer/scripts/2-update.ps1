# Now and then: the newest app and the newest tools.
. "$PSScriptRoot\common.ps1"
trap { Stop-Unknown $_ }
Show-Title 'Check for updates'
Test-Unpacked

function Get-Releases($repo, $path) {
    try { return Invoke-RestMethod "https://api.github.com/repos/$repo/$path" -Headers @{ 'User-Agent' = 'reiners-music-installer' } -TimeoutSec 30 }
    catch { Stop-Here "Can't reach GitHub.", 'Check the internet and try again in a few minutes.' }
}
function Get-Number([string]$text) { if ($text -match '(\d+(\.\d+){1,3})') { return [version]$Matches[1] } return [version]'0.0' }

Show-Step "Looking for a newer Reiner's Music"
$have = Get-AppVersion
# The newest release that has the iPhone app: not every one does. Trial ones aren't taken.
$new = $null
foreach ($release in @(Get-Releases $Repo 'releases?per_page=20') | ForEach-Object { $_ }) {
    if ($release.prerelease -or $release.draft) { continue }
    $asset = $release.assets | Where-Object { $_.name -match '^reiners-music-.+-iphone\.ipa$' } | Select-Object -First 1
    if ($asset -and (-not $new -or (Get-Number $release.tag_name) -gt (Get-Number $new.tag))) { $new = @{ tag = $release.tag_name; asset = $asset } }
}
$newApp = $false
if ($new -and (Get-Number $new.tag) -gt (Get-Number $have)) {
    Show-Text "Version $(Get-Number $new.tag) is out. You have $have."
    Save-Asset $new.asset (Join-Path $Kit 'app\Reiners-Music.ipa')
    Set-Content (Join-Path $Kit 'app\version.txt') "$(Get-Number $new.tag)" -Encoding ascii
    Show-Good "Version $(Get-Number $new.tag) is downloaded"
    $newApp = $true
} else { Show-Good "You have the newest one: $have" }

Show-Step 'Looking for newer tools (xtool)'
if (-not (Test-Installed)) {
    Show-Text 'The tools aren''t set up on this computer yet. Open "1 - Set up" first.'
} else {
    $now = (Invoke-Linux 'ready' | Out-String).Trim()
    # Their newest finished version of the same main number: a new main number (2.0) can work
    # differently, so it comes with a new installer instead.
    $latest = @(Get-Releases 'xtool-org/xtool' 'releases?per_page=50') | ForEach-Object { $_ } |
        Where-Object { -not $_.prerelease -and -not $_.draft -and (Get-Number $_.tag_name).Major -eq (Get-Number $now).Major } |
        Sort-Object { Get-Number $_.tag_name } -Descending | Select-Object -First 1
    if ($latest -and (Get-Number $latest.tag_name) -gt (Get-Number $now)) {
        Show-Text "Version $($latest.tag_name) is out. You have $now."
        $asset = $latest.assets | Where-Object name -eq 'xtool-x86_64.AppImage' | Select-Object -First 1
        if (-not $asset) { throw "xtool $($latest.tag_name) has no file for this computer." }
        Save-Asset $asset (Join-Path $Folder 'xtool.AppImage')
        Invoke-Linux 'update' 'root'
        $code = $LASTEXITCODE
        Remove-Item (Join-Path $Folder 'xtool.AppImage') -ErrorAction SilentlyContinue
        if ($code -eq 0 -and (Test-Linux 'ready')) { Show-Good "xtool is now $($latest.tag_name)" }
        else { Show-Text "The new version doesn't work with this installer, so the one you have stays. That's fine." }
    } else { Show-Good "You have the newest one: $now" }
}

Write-Host ''
if ($newApp) { Write-Host '  Plug in the iPhone and open "3 - Install on iPhone" to put the new version on it.' -ForegroundColor Green }
else { Write-Host '  Everything is up to date.' -ForegroundColor Green }
Wait-Close

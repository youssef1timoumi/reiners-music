# Makes the installer's folder and zip: pack.ps1 <version of the release> <the .ipa> <linux.tar.gz> <where>
param([Parameter(Mandatory)][version]$Version, [Parameter(Mandatory)][string]$Ipa, [Parameter(Mandatory)][string]$Linux, [Parameter(Mandatory)][string]$To)
$ErrorActionPreference = 'Stop'
$from = Split-Path $PSScriptRoot
$kit = Join-Path $To "Reiner's Music for iPhone"
if (Test-Path $kit) { Remove-Item $kit -Recurse -Force }
New-Item -ItemType Directory -Force $kit, "$kit\app", "$kit\tools" | Out-Null
Copy-Item "$from\*.cmd", "$from\READ ME FIRST.txt", "$from\scripts" $kit -Recurse
Copy-Item $Ipa "$kit\app\Reiners-Music.ipa"
Copy-Item $Linux "$kit\tools\linux.tar.gz"
Set-Content "$kit\app\version.txt" "$Version" -Encoding ascii
# Windows' line ends for Windows' files, Linux's for Linux's.
foreach ($file in Get-ChildItem $kit -Recurse -Include *.ps1, *.cmd, *.txt, *.sh, *.cs) {
    $text = [IO.File]::ReadAllText($file.FullName) -replace "`r`n", "`n"
    if ($file.Extension -ne '.sh') { $text = $text -replace "`n", "`r`n" }
    [IO.File]::WriteAllText($file.FullName, $text, (New-Object Text.UTF8Encoding $false))
}
Copy-Item $Ipa (Join-Path $To "reiners-music-$Version-iphone.ipa")
$zip = Join-Path $To "reiners-music-$Version-iphone-installer-windows.zip"
if (Test-Path $zip) { Remove-Item $zip }
& "$env:SystemRoot\System32\tar.exe" -a -c -f $zip -C $To "Reiner's Music for iPhone"
if ($LASTEXITCODE -ne 0) { throw 'The zip was not made.' }
Get-ChildItem $To -File | ForEach-Object { "{0}  {1:N0} MB" -f $_.Name, ($_.Length / 1MB) }

# Once: gets this computer ready, and signs in with an Apple account.
. "$PSScriptRoot\common.ps1"
trap { Stop-Unknown $_ }
Show-Title 'Set up (once). It takes about 10 minutes.'
Test-Unpacked

Show-Step 'Checking Windows'
if ([Environment]::OSVersion.Version.Build -lt 19041) { Stop-Here 'This Windows is too old.', 'Run Windows Update first, then open this again.' }
if ($env:PROCESSOR_ARCHITECTURE -ne 'AMD64') { Stop-Here 'This computer has a processor these tools were not made for (ARM).', 'Use another computer.' }
if ((Get-PSDrive $env:SystemDrive[0]).Free -lt 3GB) { Stop-Here "There's not enough free space on $env:SystemDrive.", 'Free up 3 GB, then open this again.' }
Show-Good 'Windows is fine'

Show-Step 'Checking Linux for Windows (WSL)'
$feature = Get-CimInstance Win32_OptionalFeature -Filter "Name='VirtualMachinePlatform'"
if (-not (Test-Path $Wsl) -or $feature.InstallState -ne 1) {
    Show-Text "It isn't here yet. Windows asks for permission: choose Yes."
    # Windows' own installer; the second way is for an older Windows that doesn't know the first.
    $do = "wsl.exe --install --no-distribution; if (-not (Test-Path '$Wsl')) { dism.exe /online /enable-feature /featurename:VirtualMachinePlatform /all /norestart; dism.exe /online /enable-feature /featurename:Microsoft-Windows-Subsystem-Linux /all /norestart; wsl.exe --update --web-download }"
    try {
        Start-Process powershell.exe -Verb RunAs -Wait -ArgumentList '-NoProfile', '-EncodedCommand', ([Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($do)))
    } catch { Stop-Here 'Windows needs your permission for this.', 'Open this again and choose Yes.' }
    if (-not (Test-Path $Wsl)) { Stop-Here "Linux for Windows didn't install.", 'Run Windows Update, restart the computer, and open this again.' }
    Write-Host ''
    Write-Host '  RESTART THE COMPUTER NOW, then open "1 - Set up" again. It goes on from here.' -ForegroundColor Yellow
    Wait-Close
    exit 0
}
Show-Good 'Linux for Windows is here'

Show-Step "Checking Apple's iPhone driver"
if (-not (Start-AppleDriver)) {
    Show-Text "It isn't here yet. It comes with iTunes, from Apple (200 MB)."
    $setup = Join-Path $env:TEMP 'iTunes64Setup.exe'
    & "$env:SystemRoot\System32\curl.exe" -fL --retry 3 --progress-bar -o $setup 'https://www.apple.com/itunes/download/win64'
    if ($LASTEXITCODE -ne 0) { Stop-Here "iTunes didn't download.", 'Check the internet and open this again.' }
    $signed = Get-AuthenticodeSignature $setup
    if ($signed.Status -ne 'Valid' -or $signed.SignerCertificate.Subject -notmatch 'O=Apple Inc\.') { Remove-Item $setup; Stop-Here "The iTunes that was downloaded isn't Apple's.", 'Open this again on another internet connection.' }
    Show-Text 'The iTunes installer opens. Choose Next, Install, then Finish.'
    Start-Process $setup -Wait
    Remove-Item $setup -ErrorAction SilentlyContinue
    if (-not (Start-AppleDriver)) { Stop-Here "Apple's driver isn't running yet.", 'Restart the computer, then open this again.' }
}
Show-Good "Apple's driver is running"

Show-Step 'Putting the tools in place'
New-Item -ItemType Directory -Force $Folder | Out-Null
Copy-Item "$PSScriptRoot\phone.sh" $Folder -Force
if (-not (Test-Path "$Folder\relay.exe")) {
    # Made here, from the source beside this script.
    Add-Type -TypeDefinition (Get-Content "$PSScriptRoot\relay.cs" -Raw) -ReferencedAssemblies System -OutputAssembly "$Folder\relay.exe" -OutputType ConsoleApplication
}
if (-not (Test-Installed)) {
    if (@(& $Wsl --list --quiet | ForEach-Object { "$_".Trim() }) -contains $Linux -and $Linux -like 'ReinersMusic*') { & $Wsl --unregister $Linux | Out-Null }
    $said = & $Wsl --import $Linux "$Folder\linux" (Join-Path $Kit 'tools\linux.tar.gz') --version 2 2>&1 | Out-String
    if (-not (Test-Installed)) {
        if ("$said" -match '0x80370102|HCS_E_HYPERV|virtualiz') {
            Stop-Here 'Virtualization is switched off on this computer.', 'It is a setting in the BIOS, the screen before Windows starts. Send Reiner a photo of this', "window and the computer's name and model: he'll tell you which key opens it.", "($((Get-CimInstance Win32_ComputerSystem).Manufacturer) $((Get-CimInstance Win32_ComputerSystem).Model))"
        }
        Stop-Here "The tools didn't start.", 'Restart the computer and open this again. If it happens again, send Reiner a photo of this:', "$said".Trim()
    }
}
Show-Good 'The tools are in place'

Show-Step 'Signing in with your Apple account'
$sign = $true
if (Test-Linux 'signed-in') {
    Show-Good "You're signed in already"
    $sign = (-not $env:REINERS_INSTALLER_TEST) -and ((Read-Host '    Sign in with another account instead? Type y for yes, or just press Enter') -match '^\s*y')
}
if ($sign -and $env:REINERS_INSTALLER_TEST) { Show-Text '(test: not signing in)'; $sign = $false; exit 0 }
if ($sign) {
    Show-Text 'Use the Apple account of the iPhone, or another one of yours. A free one is enough.'
    Show-Text 'Your email and password go to Apple only. Nobody else sees them, not even Reiner.'
    Show-Text "While you type the password, NOTHING SHOWS. That's normal: type it and press Enter."
    Show-Text 'Then your iPhone shows a code. Tap Allow, and type the code after "Code:".'
    Write-Host ''
    Invoke-Linux 'sign-in'
    if (-not (Test-Linux 'signed-in')) { Stop-Here "You aren't signed in.", 'Check the email and the password, and open this again.', 'If Apple says to accept its terms, sign in once at developer.apple.com first.' }
    Write-Host ''
    Show-Good "You're signed in"
}
Write-Host ''
Write-Host '  ALL SET. Now plug in the iPhone and open "3 - Install on iPhone".' -ForegroundColor Green
Wait-Close

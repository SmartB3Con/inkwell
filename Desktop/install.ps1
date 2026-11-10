param([switch]$NoLaunch)
$ErrorActionPreference = 'Stop'
$python = (Get-Command python).Source
& $python -c 'import tkinter, pypdfium2, PIL'
if ($LASTEXITCODE -ne 0) {
    & $python -m pip install --user -r (Join-Path $PSScriptRoot 'requirements.txt')
    if ($LASTEXITCODE -ne 0) { throw 'Could not install the desktop viewer dependencies.' }
}
$destination = Join-Path $env:LOCALAPPDATA 'Programs\InkwellPC'
New-Item -ItemType Directory -Path $destination -Force | Out-Null
foreach ($name in @('inkwell_pc.py', 'win_tray.py', 'pdf_view.py', 'README.md', 'requirements.txt')) {
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot $name) -Destination (Join-Path $destination $name) -Force
}
Copy-Item -LiteralPath (Join-Path (Split-Path $PSScriptRoot -Parent) 'AppIcon.png') -Destination (Join-Path $destination 'AppIcon.png') -Force
& $python -c 'from PIL import Image; import sys; Image.open(sys.argv[1]).save(sys.argv[2], sizes=[(16,16),(32,32),(48,48),(64,64)])' (Join-Path $destination 'AppIcon.png') (Join-Path $destination 'AppIcon.ico')
if ($LASTEXITCODE -ne 0) { throw 'Could not prepare the Inkwell icon.' }
$pythonw = Join-Path (Split-Path $python -Parent) 'pythonw.exe'
if (!(Test-Path -LiteralPath $pythonw)) { throw 'Python for Windows is required.' }
$shortcutShell = New-Object -ComObject WScript.Shell
foreach ($folder in @([Environment]::GetFolderPath('Desktop'), [Environment]::GetFolderPath('Programs'))) {
    $shortcut = $shortcutShell.CreateShortcut((Join-Path $folder 'Inkwell on PC.lnk'))
    $shortcut.TargetPath = $pythonw
    $shortcut.Arguments = '"' + (Join-Path $destination 'inkwell_pc.py') + '" --show'
    $shortcut.WorkingDirectory = $destination
    $shortcut.IconLocation = Join-Path $destination 'AppIcon.ico'
    $shortcut.Description = 'Receive Inkwell notes and send links to your iPad over Wi-Fi'
    $shortcut.Save()
}
Write-Output "Installed Inkwell on PC in $destination"
if (!$NoLaunch) {
    Start-Process -FilePath $pythonw -ArgumentList ('"' + (Join-Path $destination 'inkwell_pc.py') + '"') -WindowStyle Normal
}

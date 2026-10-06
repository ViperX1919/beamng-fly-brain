# Links the mod folder into BeamNG's unpacked mods folder so edits here are live in the game.
#   .\install.ps1               link the mod
#   .\install.ps1 -Autostart    also start the companion service (agent\service.py) at Windows sign-in,
#                               so the in-game LLM Drive app can start drivers without a terminal
#   .\install.ps1 -RemoveAutostart
param(
  [string]$UserFolder = "E:\Appdata\current",
  [switch]$Autostart,
  [switch]$RemoveAutostart
)

$source = Join-Path $PSScriptRoot "mod"
$unpacked = Join-Path $UserFolder "mods\unpacked"
$target = Join-Path $unpacked "llm_drive"
$shortcut = Join-Path ([Environment]::GetFolderPath("Startup")) "LLM Drive service.lnk"

if ($RemoveAutostart) {
  if (Test-Path $shortcut) { Remove-Item $shortcut; Write-Host "Removed $shortcut" } else { Write-Host "No autostart shortcut to remove." }
  exit 0
}

if (-not (Test-Path $unpacked)) {
  Write-Error "Mods folder not found: $unpacked. Pass -UserFolder with your BeamNG user folder."
  exit 1
}
if (Test-Path $target) {
  Write-Host "$target already exists; leaving the mod link as it is."
} else {
  New-Item -ItemType Junction -Path $target -Target $source | Out-Null
  Write-Host "Linked $target -> $source"
  Write-Host "Restart BeamNG (or press Ctrl+L in game) to load the mod."
}

if ($Autostart) {
  $pythonw = (Get-Command pythonw -ErrorAction SilentlyContinue).Source
  if (-not $pythonw) { Write-Error "pythonw.exe not found on PATH; cannot set up autostart."; exit 1 }
  $link = (New-Object -ComObject WScript.Shell).CreateShortcut($shortcut)
  $link.TargetPath = $pythonw                      # pythonw: no console window
  $link.Arguments = '"' + (Join-Path $PSScriptRoot "agent\service.py") + '"'
  $link.WorkingDirectory = $PSScriptRoot
  $link.Description = "Starts AI drivers for the BeamNG LLM Drive mod when asked from inside the game"
  $link.Save()
  Write-Host "The companion service will start at sign-in ($shortcut)."
  Write-Host "Start it now without signing out: python agent\service.py"
}

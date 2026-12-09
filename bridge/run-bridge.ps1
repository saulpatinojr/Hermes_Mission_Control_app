# Mission Control bridge launcher (repo copy — sanitized).
# The production copy on the Surface sets BRIDGE_TOKEN inline; that literal
# token must never be committed. This repo copy reads the token from the
# Windows *user* environment variable BRIDGE_TOKEN instead:
#   [Environment]::SetEnvironmentVariable('BRIDGE_TOKEN','<token>','User')
# then sign out/in (or open a fresh shell) before starting the task.
$env:BRIDGE_TOKEN = [Environment]::GetEnvironmentVariable('BRIDGE_TOKEN', 'User')
if (-not $env:BRIDGE_TOKEN) { throw 'BRIDGE_TOKEN user environment variable is not set.' }
Add-Content C:\Users\saulp\mission-control-bridge\bridge-run.log "START $(Get-Date -Format 'HH:mm:ss') tokenlen=$($env:BRIDGE_TOKEN.Length)"
& python C:\Users\saulp\mission-control-bridge\bridge.py >> C:\Users\saulp\mission-control-bridge\bridge-run.log 2>&1
Add-Content C:\Users\saulp\mission-control-bridge\bridge-run.log "EXIT $(Get-Date -Format 'HH:mm:ss') code=$LASTEXITCODE"

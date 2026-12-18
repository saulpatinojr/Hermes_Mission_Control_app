# Mission Control bridge launcher.
# Runs the bridge that sits beside this script and logs start and exit to
# bridge-run.log in the same folder. It logs nothing about the token.
#
# The token is read from the Windows *user* environment variable
# BRIDGE_TOKEN, never from this file:
#   [Environment]::SetEnvironmentVariable('BRIDGE_TOKEN','<token>','User')
# deploy-bridge.ps1 -RotateToken sets it for you. Never commit a token.
$env:BRIDGE_TOKEN = [Environment]::GetEnvironmentVariable('BRIDGE_TOKEN', 'User')
if (-not $env:BRIDGE_TOKEN) { throw 'BRIDGE_TOKEN user environment variable is not set.' }
$log = Join-Path $PSScriptRoot 'bridge-run.log'
Add-Content $log "START $(Get-Date -Format 'HH:mm:ss')"
& python (Join-Path $PSScriptRoot 'bridge.py') >> $log 2>&1
Add-Content $log "EXIT $(Get-Date -Format 'HH:mm:ss') code=$LASTEXITCODE"

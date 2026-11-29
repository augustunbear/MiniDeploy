# Run from an ordinary PowerShell window as the Windows account that will own MiniDeploy.
$ErrorActionPreference='Stop'
Write-Host 'MiniDeploy v2.8.1 installation (Windows 11)'
if(-not (Get-Command winget -ErrorAction SilentlyContinue)){throw 'winget missing: update App Installer via Microsoft Store.'}
$packages=@(
 @('Git.Git','git'),@('Docker.DockerDesktop','docker'),@('Tailscale.Tailscale','tailscale')
)
foreach($p in $packages){
  if(Get-Command $p[1] -ErrorAction SilentlyContinue){Write-Host "Already installed: $($p[0])";continue}
  Write-Host "Installing $($p[0])..."
  & winget install --id $p[0] --exact --source winget --accept-package-agreements --accept-source-agreements
  if($LASTEXITCODE -ne 0){Write-Warning "Installation $($p[0]) returned $LASTEXITCODE. Review winget output."}
}
$target=Join-Path $env:USERPROFILE 'MiniDeploy\scripts'
New-Item -ItemType Directory -Force -Path $target | Out-Null
$names=@('manage.ps1','scan-env.ps1','register-weekly.ps1')
foreach($name in $names){
 $source=Join-Path $PSScriptRoot $name
 $tokens=$null;$parseErrors=$null
 [void][System.Management.Automation.Language.Parser]::ParseFile($source,[ref]$tokens,[ref]$parseErrors)
 if($parseErrors.Count -gt 0){throw "Source syntax invalid: $name"}
}
$backup=Join-Path $target ("backup-"+(Get-Date -Format 'yyyyMMdd-HHmmss'))
New-Item -ItemType Directory -Force -Path $backup | Out-Null
foreach($name in $names){$old=Join-Path $target $name;if(Test-Path $old){Copy-Item -LiteralPath $old -Destination (Join-Path $backup $name) -Force}}
try {
 foreach($name in $names){Copy-Item -LiteralPath (Join-Path $PSScriptRoot $name) -Destination (Join-Path $target $name) -Force}
 $installed=Join-Path $target 'manage.ps1'
 $versionOutput=(& $installed version | Out-String).Trim()
 if($versionOutput -notmatch '^MiniDeploy 2\.8\.1 \('){throw "Version verification failed: $versionOutput"}
} catch {
 foreach($name in $names){$old=Join-Path $backup $name;$dest=Join-Path $target $name;if(Test-Path $old){Copy-Item $old $dest -Force}else{Remove-Item $dest -Force -ErrorAction SilentlyContinue}}
 throw "Installation failed; prior scripts restored. Details: $_"
}
Write-Host "Scripts installed to $target"
Write-Host 'Installation verified: MiniDeploy 2.8.1'
Write-Host 'NEXT: reboot if WSL/Docker asks, open Docker Desktop and accept license; enable Start Docker Desktop when you sign in.'
Write-Host 'NEXT: open Tailscale and sign in. GitHub login is optional for public repositories.'
Write-Host 'Weekly automatic updates are disabled by default; review changes manually.'

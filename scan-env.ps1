[CmdletBinding()]
param([Parameter(Mandatory=$true)][string]$RepoPath,[Parameter(Mandatory=$true)][string]$OutputFile,[switch]$Refresh)
$ErrorActionPreference='Stop'
$repo=(Resolve-Path -LiteralPath $RepoPath).Path
$found=@{}
$origins=@{}
function AddVar([string]$key,[string]$value,[string]$origin){
 if($key -notmatch '^[A-Za-z_][A-Za-z0-9_]*$'){return}
 if($key -match '^(PATH|HOME|PWD|HOSTNAME|USER|SHELL|LANG|TZ)$'){return}
 if(-not $found.ContainsKey($key)){$found[$key]=$value;$origins[$key]=@($origin)}
 else {$origins[$key]+=$origin;if(-not $found[$key] -and $value){$found[$key]=$value}}
}
$templates=@(Get-ChildItem -LiteralPath $repo -File -Recurse -ErrorAction SilentlyContinue | Where-Object {
 $_.FullName -notmatch '[\\/](\.git|node_modules|vendor|\.venv|venv|dist|build|\.next)[\\/]' -and
 $_.Name -match '^(\.env(\.example|\.sample|\.template|\.defaults|\.dist)|env\.example|example\.env|\.env\.local\.example)$' -and $_.Length -lt 1048576
} | Select-Object -First 30)
foreach($file in $templates){
 foreach($line in [System.IO.File]::ReadAllLines($file.FullName)){
  if($line -match '^\s*(?:export\s+)?([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(.*?)\s*$'){
   $key=$Matches[1];$value=$Matches[2].Trim()
   if($value -match '\s+#'){$value=($value -split '\s+#',2)[0].Trim()}
   $value=$value.Trim('"').Trim("'")
   if($value -match '(?i)(your[_ -]?|replace|example[_ -]?key|sk-xxx|changeme|placeholder|<.*>|填入|你的)'){$value=''}
   AddVar $key $value $file.Name
  }
 }
}
$composeFiles=@(Get-ChildItem -LiteralPath $repo -File -Recurse -ErrorAction SilentlyContinue | Where-Object { $_.Name -match '^(compose|docker-compose)(\.[\w-]+)?\.ya?ml$' -and $_.FullName -notmatch '[\\/](\.git|node_modules|vendor|\.venv)[\\/]' -and $_.Length -lt 1048576 } | Select-Object -First 20)
foreach($file in $composeFiles){
 $content=[System.IO.File]::ReadAllText($file.FullName)
 foreach($match in [regex]::Matches($content,'\$\{([A-Za-z_][A-Za-z0-9_]*)(?:(?::-|[-?+])([^}]*))?\}')){
  $val='';if($match.Groups[2].Success){$val=$match.Groups[2].Value};AddVar $match.Groups[1].Value $val $file.Name
 }
}
$existing=@{}
if(Test-Path -LiteralPath $OutputFile){
 foreach($line in [System.IO.File]::ReadAllLines($OutputFile)){
  if($line -match '^\s*([A-Za-z_][A-Za-z0-9_]*)=(.*)$'){$existing[$Matches[1]]=$Matches[2]}
 }
}
$lines=New-Object 'System.Collections.Generic.List[string]'
$lines.Add('# MiniDeploy local configuration - NEVER COMMIT OR SHARE')
$lines.Add('# Auto-discovered from example env files and Compose interpolation; review README for other settings.')
$lines.Add('# Empty values may be optional; scan cannot determine all required secrets.')
foreach($key in @($found.Keys | Sort-Object)){
 $value=[string]$found[$key]
 if($existing.ContainsKey($key)){$value=$existing[$key]}
 $lines.Add('# Source: '+(($origins[$key] | Select-Object -Unique) -join ', '))
 $lines.Add("$key=$value")
}
foreach($key in @($existing.Keys | Sort-Object)){
 if(-not $found.ContainsKey($key)){$lines.Add('# Preserved user-defined setting');$lines.Add("$key=$($existing[$key])")}
}
if($found.Count -eq 0 -and $existing.Count -eq 0){$lines.Add('# No env templates detected; add application-specific variables below.')}
$parent=Split-Path -Parent $OutputFile
New-Item -ItemType Directory -Force -Path $parent | Out-Null
$utf8=New-Object System.Text.UTF8Encoding($false)
$tmp="$OutputFile.tmp.$PID"
[System.IO.File]::WriteAllLines($tmp,[string[]]$lines,$utf8)
try {
 if(Test-Path -LiteralPath $OutputFile){
  [System.IO.File]::Replace($tmp,$OutputFile,"$OutputFile.bak",$true)
 } else {Move-Item -LiteralPath $tmp -Destination $OutputFile -ErrorAction Stop}
} finally {Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue}
# Restrict access to current Windows user (and SYSTEM/Administrators) when icacls is available.
if($env:OS -eq 'Windows_NT' -and (Get-Command icacls.exe -ErrorAction SilentlyContinue)){
 $identity=[System.Security.Principal.WindowsIdentity]::GetCurrent().Name
 & icacls.exe $OutputFile /inheritance:r /grant:r "${identity}:(R,W)" 'SYSTEM:(F)' 'Administrators:(F)' | Out-Null
 if($LASTEXITCODE -ne 0){Write-Warning 'Could not restrict .env ACL; review file permissions before deployment.'}
}
Write-Host "Discovered $($found.Count) environment variables from $($templates.Count) template(s) and $($composeFiles.Count) Compose file(s)."
Write-Host "Review locally: $OutputFile"

[CmdletBinding()]
param(
 [Parameter(Position=0)][ValidateSet('version','add','configure','scan','deploy','update','update-all','approve','rollback','list','status','logs','doctor','remove','backup')][string]$Action='list',
 [string]$Name,[string]$Repo,[string]$Branch='',
 [ValidateSet('auto','dockerfile','compose')][string]$Mode='auto',
 [int]$Port=0,[int]$ContainerPort=0,[int]$HttpsPort=0,
 [string]$Dockerfile='Dockerfile',[string]$ComposeFile='', [string]$Subdir='',
 [string]$HealthPath='', [string]$DataPath='',
 [switch]$NoSync,[switch]$NoServe,[switch]$Force
)
$ErrorActionPreference='Stop'
$MiniDeployVersion='2.8.1'
$Root=Join-Path $env:USERPROFILE 'MiniDeploy'
$Apps=Join-Path $Root 'apps';$Repos=Join-Path $Root 'repos';$Data=Join-Path $Root 'data';$Logs=Join-Path $Root 'logs';$History=Join-Path $Root 'history';$Backups=Join-Path $Root 'backups'
foreach($p in @($Root,$Apps,$Repos,$Data,$Logs,$History,$Backups)){[void](New-Item -ItemType Directory -Force -Path $p)}
$Lock=Join-Path $Root 'manager.lock'
function Say($s){$line="[$(Get-Date -Format 's')] $s";Write-Host $line;Add-Content -LiteralPath (Join-Path $Logs 'manager.log') -Value $line}
function Need($c){if(-not(Get-Command $c -ErrorAction SilentlyContinue)){throw "Missing $c"}}
# PowerShell 5.1 can promote native stderr (including harmless git progress) to errors.
# Capture native output with a temporary Continue preference and trust exit codes.
# Separate stdout and stderr: Docker Compose warnings must never contaminate JSON.
function QuoteNativeArg([string]$value){
 # Windows CommandLineToArgvW-compatible quoting for ProcessStartInfo.Arguments.
 if($null -eq $value){$value=''}
 if($value -notmatch '[\s"\\]' -and $value.Length -gt 0){return $value}
 $result='"';$slashes=0
 foreach($ch in $value.ToCharArray()){
  if($ch -eq '\'){$slashes++;continue}
  if($ch -eq '"'){$result+=('\' * ($slashes*2+1))+'"';$slashes=0;continue}
  $result+=('\' * $slashes)+$ch;$slashes=0
 }
 $result+=('\' * ($slashes*2))+'"'
 return $result
}
function Native([string]$command,[string[]]$arguments){
 $stdout=[IO.Path]::GetTempFileName();$stderr=[IO.Path]::GetTempFileName()
 try {
  $quoted=(@($arguments | ForEach-Object { QuoteNativeArg ([string]$_) }) -join ' ')
  $p=Start-Process -FilePath $command -ArgumentList $quoted -NoNewWindow -Wait -PassThru -RedirectStandardOutput $stdout -RedirectStandardError $stderr -ErrorAction Stop
  $out=@(Get-Content -LiteralPath $stdout -ErrorAction SilentlyContinue)
  $err=@(Get-Content -LiteralPath $stderr -ErrorAction SilentlyContinue)
  return [pscustomobject]@{Code=$p.ExitCode;Output=$out;Errors=$err}
 } finally {Remove-Item -LiteralPath $stdout,$stderr -Force -ErrorAction SilentlyContinue}
}
function Run($c,[string[]]$arg){
 $r=Native $c $arg
 foreach($line in $r.Output){Write-Host $line};foreach($line in $r.Errors){Write-Warning $line}
 if($r.Code -ne 0){throw "$c exited with code $($r.Code). Check command output above."}
}
function BuildFailureKind([string]$log){
 if($log -match '(?im)(out of memory|cannot allocate memory|killed process|exit code: 137|no space left on device)'){return 'resource'}
 if($log -match '(?im)(pip.*(error|failed)|ERROR: Could not (find|build|install)|invalid wheel|ResolutionImpossible)'){return 'pip'}
 if($log -match '(?im)(unexpected EOF|\bEOF\b|connection reset|TLS handshake timeout|i/o timeout)'){return 'transient-network'}
 return 'other'
}
function BuildWithLog([string[]]$arguments,[string]$name){
 $stamp=Get-Date -Format 'yyyyMMdd-HHmmss'
 $log=Join-Path $Logs "$name-build-$stamp.log"
 for($attempt=1;$attempt -le 2;$attempt++){
  $r=Native 'docker' $arguments
  $header="Attempt $attempt; exit code $($r.Code); $(Get-Date -Format s)"
  [IO.File]::AppendAllText($log,($header+"`r`n"+($r.Output -join "`r`n")+"`r`n"+($r.Errors -join "`r`n")+"`r`n"),(New-Object Text.UTF8Encoding($false)))
  if($r.Code -eq 0){Say "Build succeeded; full log: $log";return}
  $kind=BuildFailureKind (($r.Output+$r.Errors) -join "`n")
  Say "Build failed ($kind); full log: $log"
  if($kind -ne 'transient-network' -or $attempt -eq 2){throw "Build failed ($kind), exit $($r.Code). See $log"}
  Start-Sleep -Seconds 3
 }
}
function DoctorReport(){
 foreach($c in @('git','docker','tailscale','wsl')){if(Get-Command $c -ErrorAction SilentlyContinue){Say "OK $c"}else{Say "MISSING $c"}}
 $state=DockerState;Say "Docker state: $state"
 try{$os=Get-CimInstance Win32_OperatingSystem;Say "Windows free memory: $([math]::Round($os.FreePhysicalMemory/1MB,2)) GiB / $([math]::Round($os.TotalVisibleMemorySize/1MB,2)) GiB"}catch{Say "Windows memory check unavailable: $_"}
 try{$disk=Get-PSDrive -Name ([IO.Path]::GetPathRoot($Root).Substring(0,1));Say "MiniDeploy disk free: $([math]::Round($disk.Free/1GB,2)) GiB"}catch{Say "Disk check unavailable: $_"}
 if($state -eq 'ready'){
  $r=Native 'docker' @('info','--format','{{.NCPU}} CPUs; {{.MemTotal}} bytes Docker memory')
  if($r.Code -eq 0){Say "Docker capacity: $($r.Output -join ' ')"}
  $r=Native 'docker' @('compose','version','--short');if($r.Code -eq 0){Say "Compose version: $($r.Output -join ' ')"}
 }
 if(Get-Command wsl -ErrorAction SilentlyContinue){$r=Native 'wsl' @('--status');Say "WSL status exit: $($r.Code)"}
}
function Valid($n){if($n -notmatch '^[a-z][a-z0-9_-]{1,30}$'){throw 'Name: 2-31 lowercase letters, numbers, hyphens or underscores; must start with a letter.'}}
function ConfigPath($n){Valid $n;Join-Path $Apps "$n.json"}
function ReadApp($n){$f=ConfigPath $n;if(-not(Test-Path $f)){throw "App not found: $n"};$a=Get-Content -Raw -LiteralPath $f | ConvertFrom-Json;foreach($pair in @(@('healthPath',''),@('dataPath',''),@('autoUpdate',$false),@('lastGoodImage',''),@('lastGoodSha',''),@('pendingSha',''),@('tailnetRoute',$null))){if(-not $a.PSObject.Properties[$pair[0]]){$a|Add-Member -NotePropertyName $pair[0] -NotePropertyValue $pair[1]}};return $a}
function WriteApp($a){
 $path=ConfigPath $a.name
 $tmp="$path.tmp.$PID"; $backup="$path.bak"
 $json=$a|ConvertTo-Json -Depth 15
 $null=$json|ConvertFrom-Json
 try{
  [IO.File]::WriteAllText($tmp,$json,(New-Object Text.UTF8Encoding($false)))
  if(Test-Path -LiteralPath $path){[IO.File]::Replace($tmp,$path,$backup)}
  else{[IO.File]::Move($tmp,$path)}
 }finally{Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue}
}
function RepoPath($a){Join-Path $Repos $a.name}
function RepoUrl($repo){return ('https://github.com/'+$repo+'.git')}
function RemoteBranch($repo,$branch){
 $r=Native 'git.exe' @('ls-remote','--heads',(RepoUrl $repo),"refs/heads/$branch")
 if($r.Code -ne 0){throw "Cannot access $repo. For private repositories, authenticate Git. Details: $($r.Output -join ' ')"}
 if(-not $r.Output){throw "Branch not found: $branch"}
}
function DefaultBranch($repo){
 $r=Native 'git.exe' @('ls-remote','--symref',(RepoUrl $repo),'HEAD')
 if($r.Code -ne 0){throw "Cannot access $repo. Public repositories do not need gh login. Details: $($r.Output -join ' ')"}
 $line=@($r.Output | Where-Object {$_ -match '^ref:\s+refs/heads/([^\s]+)\s+HEAD\s*$'} | Select-Object -First 1)
 if(-not $line){throw "Cannot detect default branch for $repo; specify -Branch"}
 return ([regex]::Match([string]$line[0],'^ref:\s+refs/heads/([^\s]+)')).Groups[1].Value
}
function InvokeRepoGit($path,[string[]]$arg){Push-Location $path;try{Run 'git.exe' $arg}finally{Pop-Location}}
function GitValue($path,[string[]]$arg){
 Push-Location $path
 try{$r=Native 'git.exe' $arg;if($r.Code -ne 0){throw "Git read failed: $($r.Output -join ' ')"};return ($r.Output -join "`n").Trim()}finally{Pop-Location}
}
function CheckClean($path){if(GitValue $path @('status','--porcelain')){throw 'Local repository has modifications; update stopped.'}}
function DockerState(){
 if(-not(Get-Command docker -ErrorAction SilentlyContinue)){return 'not-installed'}
 $r=Native 'docker' @('info','--format','{{.ServerVersion}}')
 if($r.Code -ne 0){return 'unavailable'}
 $c=Native 'docker' @('compose','version')
 if($c.Code -ne 0){return 'compose-missing'}
 return 'ready'
}
function DockerReady(){
 switch(DockerState){
  'not-installed'{throw 'Docker CLI not installed. Install Docker Desktop and restart PowerShell.'}
  'unavailable'{throw 'Docker Engine unavailable (may be stopped, starting, or returning HTTP 500). Open Docker Desktop, wait for Engine running, then run docker info. If needed quit Docker Desktop, run wsl --shutdown, restart Docker Desktop. No data will be deleted.'}
  'compose-missing'{throw 'Docker Compose plugin missing. Repair/update Docker Desktop.'}
 }
}
function SafeRelative($root,$relative){if(-not $relative -or $relative -eq '.'){return [IO.Path]::GetFullPath($root)};if([IO.Path]::IsPathRooted($relative)){throw 'Absolute source paths forbidden'};$full=[IO.Path]::GetFullPath((Join-Path $root $relative));$base=[IO.Path]::GetFullPath($root).TrimEnd('\','/')+[IO.Path]::DirectorySeparatorChar;if(-not $full.StartsWith($base,[StringComparison]::OrdinalIgnoreCase)){throw 'Path traversal forbidden'};return $full}
function DiscoverDeployment([string]$base){
 $preferred=@('compose.yaml','compose.yml','docker-compose.yml','docker-compose.yaml','docker/compose.yaml','docker/compose.yml','docker/docker-compose.yml','docker/docker-compose.yaml')
 foreach($candidate in $preferred){if(Test-Path -LiteralPath (Join-Path $base $candidate)){return [pscustomobject]@{mode='compose';file=$candidate}}}
 $dockerfiles=@('Dockerfile','docker/Dockerfile')
 foreach($candidate in $dockerfiles){if(Test-Path -LiteralPath (Join-Path $base $candidate)){return [pscustomobject]@{mode='dockerfile';file=$candidate}}}
 $files=@(Get-ChildItem -LiteralPath $base -Recurse -File -ErrorAction SilentlyContinue | Where-Object {$_.FullName -notmatch '[\/](\.git|node_modules|vendor|\.venv|venv)[\/]' -and $_.Name -match '^(compose|docker-compose)(\.[\w-]+)?\.ya?ml$'} | Select-Object -First 10)
 if($files.Count -eq 1){$rel=$files[0].FullName.Substring($base.Length).TrimStart('\','/');return [pscustomobject]@{mode='compose';file=$rel}}
 if($files.Count -gt 1){throw "Multiple Compose files detected; specify -ComposeFile. Candidates: $($files.FullName -join ', ')"}
 return $null
}
function PortsCheck($a){foreach($f in @(Get-ChildItem $Apps -Filter '*.json')){if($f.BaseName -eq $a.name){continue};$other=Get-Content -Raw $f.FullName|ConvertFrom-Json;if($a.port -gt 0 -and $other.port -eq $a.port){throw 'Host port conflicts with managed app'};if(-not $a.noServe -and -not $other.noServe -and $a.httpsPort -gt 0 -and $other.httpsPort -eq $a.httpsPort){throw 'Tailscale HTTPS port conflicts with managed app'}}}
function ComposeArgs($a){$src=SafeRelative (RepoPath $a) $a.subdir;if($a.mode -eq 'dockerfile'){$f=Join-Path $Apps "$($a.name).compose.yaml";return @('-p',"mini-$($a.name)",'-f',$f,'--project-directory',$src)};$f=SafeRelative $src $a.composeFile;if(-not(Test-Path $f)){throw "Compose file missing: $f"}; $result=@('-p',"mini-$($a.name)",'--env-file',(Join-Path $Apps "$($a.name).env"),'-f',$f);$override=Join-Path $Apps "$($a.name).override.yaml";if(Test-Path $override){$result+=@('-f',$override)};$runtime=Join-Path $Apps "$($a.name).runtime.override.yaml";if(Test-Path $runtime){$result+=@('-f',$runtime)};return $result}
function ComposeBaseArgs($a){
 $src=SafeRelative (RepoPath $a) $a.subdir
 $f=SafeRelative $src $a.composeFile
 return @('-p',"mini-$($a.name)",'--env-file',(Join-Path $Apps "$($a.name).env"),'-f',$f)
}
function ComposeJson([string[]]$composeOptions){
 if(-not $composeOptions -or $composeOptions.Count -eq 0){throw 'Internal error: Compose options are empty; refusing to run without -f.'}
 $r=Native 'docker' (@('compose')+$composeOptions+@('config','--format','json'))
 if($r.Code -ne 0){throw "Compose validation failed: $($r.Errors -join ' ')"}
 try{return (($r.Output -join "`n")|ConvertFrom-Json)}catch{throw 'Compose config output is not valid JSON'}
}
function AssertNoHostNetworking($cfg){
 foreach($service in $cfg.services.PSObject.Properties){
  if([string]$service.Value.network_mode -eq 'host'){
   throw "Service $($service.Name) uses host networking; automatic private-port protection is not possible."
  }
 }
}
function PublicPorts($cfg){
 $items=@()
 foreach($service in $cfg.services.PSObject.Properties){
  foreach($port in @($service.Value.ports)){
   if($null -eq $port){continue}
   if([string]$port.host_ip -notin @('127.0.0.1','::1')){
    $items+= [pscustomobject]@{Service=$service.Name;Port=$port}
   }
  }
 }
 return $items
}
function EnsureSafeCompose($a){
 if($a.mode -ne 'compose'){return}
 $base=ComposeBaseArgs $a
 $override=Join-Path $Apps "$($a.name).override.yaml"
 $original=ComposeJson $base
 AssertNoHostNetworking $original
 $public=@(PublicPorts $original)
 if($public.Count -eq 0){return}
 if(Test-Path -LiteralPath $override){return} # ValidateCompose checks merged output
 # Never rewrite upstream networking implicitly. User reviews a separate override.
 $services=@($public | Select-Object -ExpandProperty Service -Unique)
 throw "Public port(s) in $($services -join ', '). Create a reviewed localhost-only override at $override; original repository unchanged. Deployment stopped."
}
function ValidateCompose($a){$composeOptions=ComposeArgs $a;if(-not $composeOptions){throw 'Internal error: missing Compose options'};$r=Native 'docker' (@('compose')+$composeOptions+@('config','--format','json'));if($r.Code -ne 0){throw "Compose config invalid: $($r.Errors -join ' ')"};if(-not $r.Output){throw 'Compose returned empty JSON output'};try{$cfg=($r.Output -join "`n")|ConvertFrom-Json}catch{throw 'Compose returned invalid JSON on stdout; run doctor and check Docker Compose version.'};AssertNoHostNetworking $cfg;foreach($s in $cfg.services.PSObject.Properties){foreach($p in @($s.Value.ports)){if($null -eq $p){continue};if([string]$p.host_ip -notin @('127.0.0.1','::1')){throw "Service $($s.Name) exposes a public host port; bind to 127.0.0.1 explicitly."}}};return $cfg}
function MakeCompose($a,$tag){$src=SafeRelative (RepoPath $a) $a.subdir;$df=SafeRelative $src $a.dockerfile;if(-not(Test-Path $df)){throw "Dockerfile missing: $df"};$env=Join-Path $Apps "$($a.name).env";$out=Join-Path $Apps "$($a.name).compose.yaml";$mount='';if($a.dataPath){$data=Join-Path $Data $a.name;$escaped=$data.Replace('\','/').Replace("'","''");$mount="`n    volumes:`n      - '$($escaped):$($a.dataPath)'"};$src=$src.Replace('\','/').Replace("'","''");$env=$env.Replace('\','/').Replace("'","''");$tag=$tag.Replace("'","''");@"
services:
  app:
    image: '$tag'
    restart: unless-stopped
    env_file:
      - '$env'
    ports:
      - '127.0.0.1:$($a.port):$($a.containerPort)'$mount
"@ | Set-Content -Encoding utf8 $out}
function Health($a){if(-not $a.healthPath){throw 'Health check not configured; cannot certify deployment automatically.'};$url="http://127.0.0.1:$($a.port)$($a.healthPath)";for($i=0;$i -lt 15;$i++){try{$r=Invoke-WebRequest -Uri $url -UseBasicParsing -TimeoutSec 4;if([int]$r.StatusCode -ge 200 -and [int]$r.StatusCode -lt 400){return}}catch{};Start-Sleep -Seconds 2};throw "Health check failed: $url"}
function ComposeTailnetPort($app,$service){
 if($app.noServe){return 0}
 $ports=@($service.ports | Where-Object {
  $_.host_ip -eq '127.0.0.1' -and $_.protocol -eq 'tcp' -and
  [string]$_.published -match '^\d{1,5}$' -and [int]$_.published -ge 1 -and [int]$_.published -le 65535
 } | ForEach-Object { [int]$_.published } | Sort-Object -Unique)
 if($app.port){
  if($app.port -notin $ports){throw "Port $($app.port) is not published on 127.0.0.1 by the selected Compose service."}
  return [int]$app.port
 }
 if($ports.Count -gt 1){throw 'The selected Compose service has multiple local TCP ports. Set -Port when adding the app or edit apps/NAME.json.'}
 if($ports.Count -eq 1){return $ports[0]}
 if(@($service.ports | Where-Object { $_.protocol -eq 'tcp' }).Count){
  throw 'Tailscale publication requires a fixed Compose TCP port bound to 127.0.0.1. Use -NoServe for a private service.'
 }
 return 0
}
function AssertHttpPort([int]$port){
 try{Invoke-WebRequest -Uri "http://127.0.0.1:$port/" -UseBasicParsing -TimeoutSec 5 | Out-Null}
 catch{
  if(-not $_.Exception.Response){throw "Port $port did not respond to HTTP. Publish a Web port or set noServe for a private service."}
 }
}
function ReadTailnetJson([string[]]$arguments){
 $result=Native 'tailscale' $arguments
 if($result.Code -ne 0){throw "Tailscale $($arguments -join ' ') failed: $($result.Errors -join ' ')"}
 $raw=($result.Output -join [Environment]::NewLine).Trim()
 if($raw -and $raw -ne 'No serve config'){return $raw | ConvertFrom-Json}
}
function TailnetRouteState($config,$route){
 $port=[string]$route.port
 $endpoint="$($route.host):$port"
 $listener=$config.TCP.$port
 $web=$config.Web.$endpoint
 if(-not $listener -and -not $web -and -not $config.AllowFunnel.$endpoint){return 'missing'}
 if($config.AllowFunnel.$endpoint -or -not $listener.($route.scheme)){return 'conflict'}
 $handlers=@($web.Handlers.PSObject.Properties)
 if($handlers.Count -eq 1 -and $handlers[0].Name -eq '/' -and $handlers[0].Value.Proxy -eq $route.target){return 'matching'}
 return 'conflict'
}
function StopTailnet($app){
 $route=$app.tailnetRoute
 if(-not $route){return}
 $config=ReadTailnetJson @('serve','status','--json')
 switch(TailnetRouteState $config $route){
  'matching'{Run tailscale @('serve',"--$($route.scheme)=$($route.port)",'off');Say "Stopped Tailscale route: $($route.url)"}
  'conflict'{Say "Tailscale route was changed outside MiniDeploy. Left it in place: $($route.url)"}
 }
 $app.tailnetRoute=$null
 WriteApp $app
}
function Serve($app,[int]$localPort){
 if($app.noServe -or -not $localPort){
  StopTailnet $app
  if(-not $app.noServe){Say 'No localhost TCP port to publish to Tailscale.'}
  return
 }
 Need tailscale
 $status=ReadTailnetJson @('status','--json')
 $dnsName=([string]$status.Self.DNSName).TrimEnd('.')
 if($status.BackendState -ne 'Running' -or -not $dnsName){throw 'Tailscale is not connected. Sign in and retry deployment.'}
 $scheme='http'
 $servePort=$localPort
 if($app.httpsPort){
  $scheme='https'
  $servePort=[int]$app.httpsPort
  if($dnsName -notin @($status.CertDomains)){throw 'Tailscale HTTPS certificates are not enabled. Enable them on the tailnet or set httpsPort to 0 for HTTP.'}
 }
 if($servePort -lt 1 -or $servePort -gt 65535){throw "Invalid Tailscale port: $servePort"}
 $route=[pscustomobject]@{
  host=$dnsName; port=$servePort; scheme=$scheme; target="http://127.0.0.1:$localPort"
  url="${scheme}://${dnsName}:${servePort}/"
 }
 $config=ReadTailnetJson @('serve','status','--json')
 $state=TailnetRouteState $config $route
 if($state -eq 'conflict'){throw "Tailscale port $servePort is already in use. MiniDeploy did not change this route."}
 $previous=$app.tailnetRoute
 if($previous -and ($previous.url -ne $route.url -or $previous.target -ne $route.target)){StopTailnet $app}
 if($state -eq 'missing'){
  Run tailscale @('serve','--bg',"--$scheme=$servePort",$route.target)
  $app.tailnetRoute=$route
  try{WriteApp $app}
  catch{
   $saveError=$_
   $app.tailnetRoute=$null
   try{
    $config=ReadTailnetJson @('serve','status','--json')
    if((TailnetRouteState $config $route) -eq 'matching'){
     Run tailscale @('serve',"--$scheme=$servePort",'off')
    }
   }catch{Say "Could not remove the new Tailscale route after saving its ownership failed: $($route.url)"}
   throw $saveError
  }
 }
 Say "Available on Tailscale: $($route.url)"
}
function Backup($a){if(-not $a.dataPath){throw 'No managed data path declared; backup requires application-specific procedure.'};$source=Join-Path $Data $a.name;if(-not(Test-Path $source)){throw 'Data directory missing'};$target=Join-Path $Backups "$($a.name)-$(Get-Date -Format 'yyyyMMdd-HHmmss').zip";Compress-Archive -LiteralPath $source -DestinationPath $target -CompressionLevel Optimal;Say "File backup created: $target (NOT a database-consistent backup)";return $target}
function DeployDocker($a,$revision){DockerReady;PortsCheck $a;$src=SafeRelative (RepoPath $a) $a.subdir;$df=SafeRelative $src $a.dockerfile;$tag="minideploy/$($a.name):$revision-$(Get-Date -Format 'yyyyMMddHHmmss')";BuildWithLog @('build','--progress=plain','-f',$df,'-t',$tag,$src) $a.name;MakeCompose $a $tag;[void](ValidateCompose $a);$composeOptions=ComposeArgs $a;Run docker (@('compose')+$composeOptions+@('up','-d','--no-build'));Health $a;return $tag}
function PrepareRuntimeEnvironment($a,[string[]]$chosen){
 # Generated files are separate from the user's reviewed network override and upstream repo.
 # Only non-empty values are forwarded. Explicit service.environment values have precedence.
 $source=Join-Path $Apps "$($a.name).env"
 $runtime=Join-Path $Apps "$($a.name).runtime.env"
 $overlay=Join-Path $Apps "$($a.name).runtime.override.yaml"
 if(-not(Test-Path -LiteralPath $source)){throw "Missing app env file: $source"}
 $lines=New-Object 'System.Collections.Generic.List[string]'
 foreach($line in [IO.File]::ReadAllLines($source)){
  if($line -match '^\s*#' -or -not $line.Trim()){continue}
  if($line -match '^([A-Za-z_][A-Za-z0-9_]*)=(.*)$'){
   if($Matches[2].Trim().Length -gt 0){$lines.Add($line)}
  }
 }
 if($lines.Count -eq 0){
  Remove-Item -LiteralPath $overlay,$runtime -Force -ErrorAction SilentlyContinue
  Say 'No non-empty app env values to inject; preserving upstream Compose defaults.'
  return
 }
 $tmp="$runtime.tmp.$PID"
 try{
  [IO.File]::WriteAllLines($tmp,[string[]]$lines,(New-Object Text.UTF8Encoding($false)))
  Move-Item -LiteralPath $tmp -Destination $runtime -Force
 }finally{Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue}
 # Windows ACL: current user + SYSTEM only; fail closed when ACL hardening fails.
 $identity=[Security.Principal.WindowsIdentity]::GetCurrent().Name
 $acl=New-Object System.Security.AccessControl.FileSecurity
 $acl.SetAccessRuleProtection($true,$false)
 $rule=New-Object System.Security.AccessControl.FileSystemAccessRule($identity,'FullControl','Allow')
 $system=New-Object System.Security.AccessControl.FileSystemAccessRule('NT AUTHORITY\SYSTEM','FullControl','Allow')
 $acl.AddAccessRule($rule);$acl.AddAccessRule($system)
 Set-Acl -LiteralPath $runtime -AclObject $acl
 $path=$runtime.Replace('\','/').Replace("'","''")
 $yaml=New-Object 'System.Collections.Generic.List[string]'
 $yaml.Add('services:')
 foreach($name in $chosen){
  $yaml.Add("  $($name):")
  $yaml.Add('    env_file:')
  $yaml.Add("      - '$path'")
 }
 $tmp="$overlay.tmp.$PID"
 try{
  [IO.File]::WriteAllLines($tmp,[string[]]$yaml,(New-Object Text.UTF8Encoding($false)))
  Move-Item -LiteralPath $tmp -Destination $overlay -Force
 }finally{Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue}
 Say "Prepared runtime env for $($chosen -join ', ') ($($lines.Count) non-empty entries); values not logged."
}
function AssertComposeRunning($a,[string[]]$chosen){
 $opts=ComposeArgs $a
 $r=Native 'docker' (@('compose')+$opts+@('ps','--format','json'))
 if($r.Code -ne 0){throw 'Unable to verify Compose service state after startup.'}
 $raw=($r.Output -join "`n").Trim()
 if(-not $raw){throw 'Compose returned no running containers.'}
 $items=@()
 try{if($raw.StartsWith('[')){$items=@($raw | ConvertFrom-Json)}else{foreach($line in $r.Output){if($line.Trim()){$items+=($line|ConvertFrom-Json)}}}}catch{throw 'Unable to parse Compose service status.'}
 foreach($name in $chosen){
  $matches=@($items | Where-Object {$_.Service -eq $name})
  if(-not $matches){throw "Service '$name' has no container after deployment."}
  foreach($item in $matches){
   if($item.State -ne 'running'){throw "Service '$name' is not running (state: $($item.State))."}
   if($item.Health -and $item.Health -ne 'healthy'){throw "Service '$name' health is $($item.Health)."}
  }
 }
}
function WaitComposeHealth($a,[string[]]$chosen){
 for($i=0;$i -lt 15;$i++){try{AssertComposeRunning $a $chosen;return}catch{if($i -eq 14){throw};Start-Sleep -Seconds 2}}
}
function DeployCompose($a){
 DockerReady
 EnsureSafeCompose $a
 # Determine target services without any stale generated runtime override.
 $runtimeOverlay=Join-Path $Apps "$($a.name).runtime.override.yaml"
 $previousRuntime=Join-Path $Apps "$($a.name).runtime.env"
 # Recreate generated config for each deployment, so deleted env values cannot persist.
 Remove-Item -LiteralPath $runtimeOverlay -Force -ErrorAction SilentlyContinue
 $cfg=ValidateCompose $a
 $services=@($cfg.services.PSObject.Properties.Name)
 if($a.PSObject.Properties['service'] -and $a.service){
  if($services -notcontains $a.service){throw "Service '$($a.service)' not found. Available: $($services -join ', ')"}
  $chosen=@($a.service)
 }elseif($services -contains 'server'){$chosen=@('server')}
 elseif($services.Count -eq 1){$chosen=$services}
 else{throw "Multiple Compose services: $($services -join ', '). Set 'service' in apps/NAME.json before deployment."}
 if(-not ($a.healthPath -and $a.port -gt 0) -and -not $cfg.services.($chosen[0]).healthcheck){throw 'Set healthPath and localhost port, or define a real Compose healthcheck before deployment.'}
 PrepareRuntimeEnvironment $a $chosen
 # Validate the final merged config, including the generated env_file layer.
 $cfg=ValidateCompose $a
 $tailnetPort=ComposeTailnetPort $a $cfg.services.($chosen[0])
 $composeOptions=ComposeArgs $a
 if($cfg.services.($chosen[0]).build){BuildWithLog (@('compose')+$composeOptions+@('build','--progress','plain')+$chosen) $a.name}
 Run docker (@('compose')+$composeOptions+@('up','-d','--no-build')+$chosen)
 WaitComposeHealth $a $chosen
 if($a.healthPath -and $a.port -gt 0){Health $a}
 Say "Compose running: $($chosen -join ', '). Application-level readiness still requires a health endpoint."
 Say 'Compose rollback and database-consistent backups are NOT supported.'
 return $tailnetPort
}
function Deploy($a){
 if($a.noServe){StopTailnet $a}
 $path=RepoPath $a
 $sha=GitValue $path @('rev-parse','HEAD')
 if($a.mode -eq 'dockerfile'){
  try{$tag=DeployDocker $a $sha}
  catch{if($a.lastGoodImage){try{Restore $a}catch{Say "Restore also failed: $_"}};throw}
  $a.lastGoodSha=$sha
  $a.lastGoodImage=$tag
  WriteApp $a
  Say "Healthy deployment: $($a.name) $sha"
  $tailnetPort=$a.port
 }else{
  $tailnetPort=DeployCompose $a
  Say "Compose deployment: $($a.name)"
  if($tailnetPort -and -not ($a.healthPath -and $a.port -gt 0)){AssertHttpPort $tailnetPort}
 }
 Serve $a $tailnetPort
}
function Update($a,$sync){$path=RepoPath $a;CheckClean $path;$old=GitValue $path @('rev-parse','HEAD');if($sync){InvokeRepoGit $path @('fetch','origin',$a.branch)};$new=GitValue $path @('rev-parse',"origin/$($a.branch)");if($new -eq $old){Say "No changes: $($a.name)";return};Say "Available revision: $($a.name) $old -> $new (working tree unchanged)";$a.pendingSha=$new;WriteApp $a;if(-not $a.autoUpdate){Say 'Update staged only; source tree unchanged. Review before deploying.';return};Say 'Automatic deployment disabled until safe revision switch and rollback are implemented.';return}
function Restore($a){if($a.mode -ne 'dockerfile' -or -not $a.lastGoodImage){throw 'No known-good image to restore; manual recovery required'};$image=Native 'docker' @('image','inspect',$a.lastGoodImage);if($image.Code -ne 0){throw "Known-good image missing: $($a.lastGoodImage)"};MakeCompose $a $a.lastGoodImage;$composeOptions=ComposeArgs $a;Run docker (@('compose')+$composeOptions+@('up','-d','--no-build'));Health $a;Say "Restored image $($a.lastGoodImage); database not rolled back"}
$mutex=$null
try{
 $mutex=New-Object System.Threading.Mutex($false,'Local\MiniDeployManager');if(-not $mutex.WaitOne(0)){throw 'Another MiniDeploy operation is running.'}
 switch($Action){
 'version'{Write-Output "MiniDeploy $MiniDeployVersion ($PSCommandPath)";break}
 'doctor'{DoctorReport;break}
 'add'{Valid $Name;if($Repo -notmatch '^[\w.-]+/[\w.-]+$'){throw 'Use -Repo OWNER/REPO'};if(Test-Path (ConfigPath $Name)){Say "Already registered: $Name. Use status -Name $Name or deploy -Name $Name.";break};Need git.exe;if(-not $Branch){$Branch=DefaultBranch $Repo}else{RemoteBranch $Repo $Branch};$path=Join-Path $Repos $Name;if(Test-Path $path){if(-not(Test-Path (Join-Path $path '.git'))){throw "Existing directory is not a Git repository: $path. Files were preserved."};$remote=GitValue $path @('remote','get-url','origin');$remoteNormalized=($remote -replace '^git@github.com:', 'https://github.com/' -replace '\.git$', '' -replace '/$', '').ToLowerInvariant();$expected=('https://github.com/'+$Repo).ToLowerInvariant();if($remoteNormalized -ne $expected){throw "Existing clone origin does not match requested repository: $remote. Existing files preserved."};$actualBranch=GitValue $path @('branch','--show-current');if($actualBranch -ne $Branch){throw "Existing clone is on branch '$actualBranch' but requested '$Branch'. Select the correct -Branch or switch branches manually."};Say "Reusing existing clone: $path (no clone required)"}else{Run git.exe @('clone','--quiet','--branch',$Branch,'--single-branch','--',(RepoUrl $Repo),$path)};$base=SafeRelative $path $Subdir;if($Mode -eq 'auto'){$detected=DiscoverDeployment $base;if(-not $detected){throw 'No Compose file or Dockerfile found. Use -ComposeFile or -Dockerfile after checking repository docs.'};$Mode=$detected.mode;if($Mode -eq 'compose'){$ComposeFile=$detected.file}else{$Dockerfile=$detected.file}};if($Mode -eq 'compose' -and -not $ComposeFile){$detected=DiscoverDeployment $base;if($detected -and $detected.mode -eq 'compose'){$ComposeFile=$detected.file}else{throw 'Specify -ComposeFile'}};if($Mode -eq 'compose' -and -not(Test-Path -LiteralPath (SafeRelative $base $ComposeFile))){throw "Compose file not found: $ComposeFile"};if($Mode -eq 'dockerfile' -and -not(Test-Path (SafeRelative $base $Dockerfile))){if($Dockerfile -eq 'Dockerfile' -and (Test-Path (Join-Path $base 'docker/Dockerfile'))){$Dockerfile='docker/Dockerfile'}else{throw "Dockerfile not found: $Dockerfile. Try -Mode auto or -Mode compose."}};if($Mode -eq 'dockerfile' -and ($Port -lt 1024 -or $Port -gt 65535 -or $ContainerPort -lt 1 -or $ContainerPort -gt 65535)){throw 'Dockerfile mode needs -Port 1024..65535 and -ContainerPort 1..65535'};if($HttpsPort -lt 0 -or $HttpsPort -gt 65535){throw 'Invalid HTTPS port'};if($HealthPath -and $HealthPath -notmatch '^/[A-Za-z0-9/_?&=.-]*$'){throw 'HealthPath must start with /'};if($DataPath -and ($DataPath -notmatch '^/[A-Za-z0-9/_.-]+$' -or $DataPath -match '\.\.')){throw 'DataPath must be absolute container path'};$a=[pscustomobject]@{name=$Name;repo=$Repo;branch=$Branch;service='';mode=$Mode;port=$Port;containerPort=$ContainerPort;httpsPort=$HttpsPort;dockerfile=$Dockerfile;composeFile=$ComposeFile;subdir=$Subdir;healthPath=$HealthPath;dataPath=$DataPath;noServe=[bool]$NoServe;tailnetRoute=$null;autoUpdate=$false;lastGoodSha='';lastGoodImage='';pendingSha=''};PortsCheck $a;[void](New-Item -ItemType Directory -Force (Join-Path $Data $Name));& (Join-Path $PSScriptRoot 'scan-env.ps1') -RepoPath $path -OutputFile (Join-Path $Apps "$Name.env");WriteApp $a;Say "Added $Name; edit $(Join-Path $Apps "$Name.env") then deploy.";break}
 'configure'{$a=ReadApp $Name;notepad (Join-Path $Apps "$Name.env");break}
 'scan'{$a=ReadApp $Name;& (Join-Path $PSScriptRoot 'scan-env.ps1') -RepoPath (RepoPath $a) -OutputFile (Join-Path $Apps "$Name.env");break}
 'deploy'{$a=ReadApp $Name;if($a.mode -eq 'dockerfile' -and -not $a.healthPath){throw 'Set healthPath in apps/NAME.json before deploying (or use Compose with manual validation).'};Deploy $a;break}
 'update' {Update (ReadApp $Name) (-not $NoSync);break}
 'update-all'{$failed=0;foreach($f in @(Get-ChildItem $Apps -Filter '*.json')){try{Update (ReadApp $f.BaseName) (-not $NoSync)}catch{Say "FAILED $($f.BaseName): $_";$failed++}};if($failed){throw "$failed updates failed"};break}
 'approve'{$a=ReadApp $Name;if(-not $a.pendingSha){throw 'No pending revision'};if($a.mode -eq 'compose'){throw 'Compose approval/rollback unsupported; source was not switched. Review the pending revision and update manually with an application-specific backup.'};if($a.dataPath -and -not $Force){throw 'Persistent data: take an application-consistent backup, then rerun approve -Force.'};$current=GitValue (RepoPath $a) @('rev-parse','HEAD');if($current -ne $a.pendingSha){throw 'Pending revision is not checked out. Explicitly switch to the reviewed revision before approval.'};try{$tag=DeployDocker $a $a.pendingSha;$a.lastGoodSha=$a.pendingSha;$a.lastGoodImage=$tag;$a.pendingSha='';WriteApp $a;Say 'Approved and healthy'}catch{Say "Approval failed: $_";Restore $a;throw};Serve $a $a.port;break}
 'rollback'{$a=ReadApp $Name;Restore $a;Serve $a $a.port;break}
 'backup'{$a=ReadApp $Name;[void](Backup $a);break}
 'list'{foreach($f in @(Get-ChildItem $Apps -Filter '*.json')){$a=ReadApp $f.BaseName;Write-Host "$($a.name) $($a.mode) $($a.repo) port=$($a.port) pending=$($a.pendingSha)"};break}
 'status'{if($Name){$a=ReadApp $Name;Say "Registered: $($a.name) repo=$($a.repo) mode=$($a.mode) port=$($a.port)";if($a.tailnetRoute){Say "Managed Tailscale route: $($a.tailnetRoute.url)"}}else{Say "Registered apps: $(@(Get-ChildItem $Apps -Filter '*.json').Count)"};$state=DockerState;if($state -ne 'ready'){Say "Runtime status: unknown (Docker $state). Start/repair Docker Desktop to inspect containers.";break};if($Name){if($a.mode -eq 'dockerfile' -and -not(Test-Path (Join-Path $Apps "$($a.name).compose.yaml"))){Say 'Runtime: not deployed yet (no generated Compose file).';break};$ca=ComposeArgs $a;$r=Native 'docker' (@('compose')+$ca+@('ps'));if($r.Code -eq 0){$r.Output|ForEach-Object{Write-Host $_}}else{Say "Docker runtime query failed (registration intact): $($r.Output -join ' ')"}}else{Run docker @('ps')};break}
 'logs'{$a=ReadApp $Name;$ca=ComposeArgs $a;Run docker (@('compose')+$ca+@('logs','--tail','150'));break}
 'remove'{$a=ReadApp $Name;StopTailnet $a;$ca=ComposeArgs $a;Run docker (@('compose')+$ca+@('down'));Say 'Stopped; configuration and data retained.';break}
 }
}catch{Write-Error $_;exit 1}finally{if($mutex){try{$mutex.ReleaseMutex()}catch{};$mutex.Dispose()}}

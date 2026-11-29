$ErrorActionPreference = 'Stop'
$scriptPath = Join-Path $PSScriptRoot '..\manage.ps1'
$setupPath = Join-Path $PSScriptRoot '..\setup.ps1'
$script = Get-Content -LiteralPath $scriptPath -Raw
$setup = Get-Content -LiteralPath $setupPath -Raw
function Assert([bool]$condition,[string]$message){if(-not $condition){throw "FAILED: $message"}}
$tokens=$null;$errors=$null
[void][System.Management.Automation.Language.Parser]::ParseFile((Resolve-Path $scriptPath).Path,[ref]$tokens,[ref]$errors)
Assert ($errors.Count -eq 0) "manage.ps1 syntax: $($errors -join ', ')"
[void][System.Management.Automation.Language.Parser]::ParseFile((Resolve-Path $setupPath).Path,[ref]$tokens,[ref]$errors)
Assert ($errors.Count -eq 0) "setup.ps1 syntax: $($errors -join ', ')"
Assert ($script -match "MiniDeployVersion='2.8.1'") 'manager version'
Assert ($setup -match 'MiniDeploy 2\.8\.1') 'installer version regex'
Assert ($setup -match '\^MiniDeploy 2\\\.8\\\.1') 'installer verification regex'
Assert ($script -match 'function BuildWithLog') 'build log and limited retry'
Assert ($script -match 'function DoctorReport') 'resource doctor'
Assert ($script -notmatch "--no-deps'\)") 'dependency-aware Compose startup'
Assert ($script -match 'AssertNoHostNetworking') 'host network guard'
Assert ($script -match 'function QuoteNativeArg') 'native argument quoting'
Write-Output 'PASS: PowerShell parser and release invariants'

Assert ($script -match 'function PrepareRuntimeEnvironment') 'runtime env generation'
Assert ($script -match 'runtime.override.yaml') 'generated override layer'
Assert ($script -notmatch 'function AssertComposeEnvironment') 'removed all-keys blocker'

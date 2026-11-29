$ErrorActionPreference = 'Stop'
$manager = Join-Path $PSScriptRoot '..\manage.ps1'
$ast = [System.Management.Automation.Language.Parser]::ParseFile($manager, [ref]$null, [ref]$null)
foreach ($definition in $ast.FindAll({param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst]}, $false)) {
    . ([scriptblock]::Create($definition.Extent.Text))
}

function Assert-Equal($actual, $expected, [string]$message) {
    if ($actual -ne $expected) { throw "$message (expected '$expected', got '$actual')" }
}

function Assert-Throws([scriptblock]$action, [string]$pattern) {
    try { & $action } catch {
        if ($_ -match $pattern) { return }
        throw
    }
    throw "Expected error matching '$pattern'"
}

function Native([string]$command, [string[]]$arguments) {
    if ($command -ne 'tailscale') { throw "Unexpected native command $command" }
    switch ($arguments[0]) {
        'status' {
            return [pscustomobject]@{
                Code = 0
                Output = @('{"BackendState":"Running","Self":{"DNSName":"test.example.ts.net."},"CertDomains":[]}')
                Errors = @()
            }
        }
        'serve' {
            return [pscustomobject]@{Code = 0; Output = @($script:serveConfig); Errors = @()}
        }
    }
    throw "Unexpected native arguments: $arguments"
}

function Run($command, [string[]]$arguments) {
    if ($command -ne 'tailscale') { throw "Unexpected native command $command" }
    $script:calls.Add(($arguments -join ' '))
    if ($script:publishFails) { throw 'Simulated Tailscale error' }
}

function Say($message) { $script:messages.Add($message) }
function Need($command) { Assert-Equal $command tailscale 'Only Tailscale is required during publication' }
function WriteApp($app) { $script:writtenApps.Add($app.name) }

$script:calls = New-Object 'System.Collections.Generic.List[string]'
$script:messages = New-Object 'System.Collections.Generic.List[string]'
$script:writtenApps = New-Object 'System.Collections.Generic.List[string]'
$script:serveConfig = '{}'
$script:publishFails = $false
$app = [pscustomobject]@{name = 'example'; port = 8080; httpsPort = 0; noServe = $false; tailnetRoute = $null}

Serve $app 8080
Assert-Equal $script:calls[0] 'serve --bg --http=8080 http://127.0.0.1:8080' 'Default publication uses Tailscale HTTP on the application port'
Assert-Equal $app.tailnetRoute.url 'http://test.example.ts.net:8080/' 'The created route is stored'

$script:serveConfig = '{"TCP":{"8080":{"HTTP":true}},"Web":{"test.example.ts.net:8080":{"Handlers":{"/":{"Proxy":"http://127.0.0.1:8080"}}}}}'
Serve $app 8080
Assert-Equal $script:calls.Count 1 'Redeploy reuses a matching route'

StopTailnet $app
Assert-Equal $script:calls[1] 'serve --http=8080 off' 'Stopping an app removes its owned Tailscale route'
Assert-Equal $app.tailnetRoute $null 'Stopped app has no managed route'

$script:serveConfig = '{"TCP":{"8080":{"HTTPS":true}},"Web":{"test.example.ts.net:8080":{"Handlers":{"/":{"Proxy":"http://127.0.0.1:7777"}}}},"AllowFunnel":{"test.example.ts.net:8080":true}}'
Assert-Throws { Serve $app 8080 } 'already in use'
Assert-Equal $script:calls.Count 2 'An occupied or public route is never overwritten'

$app.noServe = $true
Serve $app 8080
Assert-Equal $script:calls.Count 2 'NoServe disables publication'
$app.noServe = $false
$app.httpsPort = 8443
Assert-Throws { Serve $app 8080 } 'HTTPS certificates'
$app.httpsPort = 0

$server = [pscustomobject]@{ports = @([pscustomobject]@{host_ip = '127.0.0.1'; protocol = 'tcp'; published = '8080'})}
Assert-Equal (ComposeTailnetPort $app $server) 8080 'An explicit port must belong to the selected service'
$app.port = 0
Assert-Equal (ComposeTailnetPort $app $server) 8080 'A single localhost Compose port is detected'
$server.ports += [pscustomobject]@{host_ip = '127.0.0.1'; protocol = 'tcp'; published = '8081'}
Assert-Throws { ComposeTailnetPort $app $server } 'multiple.*-Port'
$app.port = 8081
Assert-Equal (ComposeTailnetPort $app $server) 8081 'An explicit port resolves an ambiguous Compose service'
$app.port = 9999
Assert-Throws { ComposeTailnetPort $app $server } 'not published'
$app.port = 0
Assert-Equal (ComposeTailnetPort $app ([pscustomobject]@{ports = @()})) 0 'A worker service needs no Tailnet route'

$script:serveConfig = '{}'
$script:publishFails = $true
function RepoPath($app) { 'fixture' }
function GitValue($path, $arguments) { '123456' }
function DeployDocker($app, $revision) { 'minideploy/example:123456' }
function DeployCompose($app) { 8081 }
function AssertHttpPort($port) { Assert-Equal $port 8081 'Compose probes its detected HTTP port' }
function Restore($app) { throw 'Healthy images must not roll back after failed publication' }
$app | Add-Member -NotePropertyName mode -NotePropertyValue 'dockerfile'
$app | Add-Member -NotePropertyName lastGoodSha -NotePropertyValue ''
$app | Add-Member -NotePropertyName lastGoodImage -NotePropertyValue ''
$app.port = 8080
Assert-Throws { Deploy $app } 'Tailscale error'
Assert-Equal $app.lastGoodImage 'minideploy/example:123456' 'A healthy Docker deployment is saved before publishing'
$script:publishFails = $false
$app.mode = 'compose'
Deploy $app
Assert-Equal $script:calls[$script:calls.Count - 1] 'serve --bg --http=8081 http://127.0.0.1:8081' 'Compose deploy publishes after container health checks'

Write-Output 'PASS: Tailnet publication, route ownership, Compose port detection, and publication failure isolation'

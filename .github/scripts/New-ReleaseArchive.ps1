[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Commit,
    [Parameter(Mandatory)]
    [ValidatePattern('^v[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z]+([.-][0-9A-Za-z-]+)*)?$')]
    [string]$Tag,
    [Parameter(Mandatory)][string]$OutputDirectory,
    [string]$RepositoryPath = (Join-Path $PSScriptRoot '..\..')
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.IO.Compression.FileSystem

$files = @(
    'AUDIT-AND-TESTS.md', 'README.md', 'RELEASE-NOTES.md',
    'manage.ps1', 'register-weekly.ps1', 'scan-env.ps1', 'setup.ps1',
    'tests/SmokeTest.ps1', 'tests/TailnetTest.ps1'
)
$revision = git -C $RepositoryPath rev-parse --verify --end-of-options "$Commit^{commit}"
if ($LASTEXITCODE -ne 0) { throw 'Invalid release commit.' }

$tracked = @(git -C $RepositoryPath ls-tree -r $revision -- $files)
if ($LASTEXITCODE -ne 0 -or $tracked.Count -ne $files.Count -or
    @($tracked | Where-Object { $_ -notmatch '^100(644|755) blob ' }).Count) {
    throw 'Every file in the release allowlist must be a tracked regular file.'
}

$credentialPattern = '-----BEGIN ([A-Z ]+ )?PRIVATE KEY-----|gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,}|(AKIA|ASIA)[A-Z0-9]{16}|tskey-[A-Za-z0-9_-]{10,}|sk-[A-Za-z0-9_-]{20,}|https?://[^/[:space:]]+:[^@/[:space:]]+@'
$matches = @(git -C $RepositoryPath grep -I -l -E -e $credentialPattern $revision -- $files)
if ($LASTEXITCODE -eq 0) { throw "Found credential-like content in: $($matches -join ', ')" }
if ($LASTEXITCODE -ne 1) { throw 'Could not scan the release files.' }

$packageName = "MiniDeploy-$Tag"
$archivePath = Join-Path (Resolve-Path -LiteralPath $OutputDirectory).Path "$packageName.zip"
if (Test-Path -LiteralPath $archivePath) { throw "The output file already exists: $archivePath" }

try {
    git -C $RepositoryPath archive --format=zip "--prefix=$packageName/" "--output=$archivePath" $revision -- $files
    if ($LASTEXITCODE -ne 0) { throw 'Git could not create the installer ZIP.' }

    $zip = [IO.Compression.ZipFile]::OpenRead($archivePath)
    try {
        $actual = @($zip.Entries | Where-Object Name | ForEach-Object FullName)
        $expected = @($files | ForEach-Object { "$packageName/$_" })
        if (Compare-Object ($expected | Sort-Object) ($actual | Sort-Object) -CaseSensitive) {
            throw 'The archive contains an unexpected file inventory.'
        }
    } finally { $zip.Dispose() }

    [pscustomobject]@{
        Path = $archivePath
        Sha256 = (Get-FileHash -LiteralPath $archivePath -Algorithm SHA256).Hash
    }
} catch {
    Remove-Item -LiteralPath $archivePath -ErrorAction SilentlyContinue
    throw
}

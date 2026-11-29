$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.IO.Compression.FileSystem

$packager = Join-Path $PSScriptRoot '..\scripts\New-ReleaseArchive.ps1'
$tempParent = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\', '/')
$tempName = "minideploy-archive-test-$([guid]::NewGuid().ToString('N'))"
$tempPath = Join-Path $tempParent $tempName
$repository = Join-Path $tempPath 'repository'
$output = Join-Path $tempPath 'output'
$expected = @(
    'AUDIT-AND-TESTS.md', 'README.md', 'RELEASE-NOTES.md',
    'manage.ps1', 'register-weekly.ps1', 'scan-env.ps1', 'setup.ps1',
    'tests/SmokeTest.ps1', 'tests/TailnetTest.ps1'
)

function Commit-Fixture([string]$message) {
    git -C $repository add --all
    if ($LASTEXITCODE -ne 0) { throw 'Could not stage the archive test fixture.' }
    git -C $repository -c user.name='Archive test' -c user.email='archive-test@example.invalid' commit --quiet -m $message
    if ($LASTEXITCODE -ne 0) { throw 'Could not commit the archive test fixture.' }
}

try {
    New-Item -ItemType Directory -Path $tempPath | Out-Null
    foreach ($path in @($repository, $output, (Join-Path $repository 'tests'), (Join-Path $repository 'apps'))) {
        New-Item -ItemType Directory -Path $path | Out-Null
    }
    git -C $repository init --quiet
    if ($LASTEXITCODE -ne 0) { throw 'Could not initialize the archive test fixture.' }

    foreach ($file in $expected) {
        Set-Content -LiteralPath (Join-Path $repository $file) -Value '# Versioned release fixture'
    }
    Set-Content -LiteralPath (Join-Path $repository '.env') -Value 'LOCAL_TOKEN=fake-value-for-test'
    Set-Content -LiteralPath (Join-Path $repository 'apps/settings.json') -Value '{"local":true}'
    Set-Content -LiteralPath (Join-Path $repository 'notes.md') -Value '# Extra tracked document'
    Commit-Fixture 'Add release fixtures and local configuration'
    Set-Content -LiteralPath (Join-Path $repository 'manage.ps1') -Value '# Uncommitted local change'

    $result = & $packager -RepositoryPath $repository -Commit HEAD -Tag 'v2.8.2-rc.1' -OutputDirectory $output
    if ((Split-Path -Leaf $result.Path) -ne 'MiniDeploy-v2.8.2-rc.1.zip') { throw 'Unexpected installer filename.' }
    if ((Get-FileHash -LiteralPath $result.Path -Algorithm SHA256).Hash -ne $result.Sha256) { throw 'ZIP checksum mismatch.' }
    $zip = [IO.Compression.ZipFile]::OpenRead($result.Path)
    try {
        $entries = @($zip.Entries | Where-Object Name | ForEach-Object FullName)
        $expectedEntries = @($expected | ForEach-Object { "MiniDeploy-v2.8.2-rc.1/$_" })
        if (Compare-Object ($expectedEntries | Sort-Object) ($entries | Sort-Object) -CaseSensitive) {
            throw 'The ZIP must contain only the nine release files, even when local configuration is tracked.'
        }
        $entry = $zip.GetEntry('MiniDeploy-v2.8.2-rc.1/manage.ps1')
        $reader = [IO.StreamReader]::new($entry.Open())
        try {
            if ($reader.ReadToEnd().Trim() -ne '# Versioned release fixture') { throw 'The archive included uncommitted content.' }
        } finally { $reader.Dispose() }
    } finally { $zip.Dispose() }

    $syntheticSecret = 'ghp_' + ('x' * 36)
    Set-Content -LiteralPath (Join-Path $repository 'manage.ps1') -Value "# Fixture $syntheticSecret"
    Commit-Fixture 'Introduce a synthetic token in an allowlisted file'
    $blocked = $false
    try {
        & $packager -RepositoryPath $repository -Commit HEAD -Tag 'v2.8.2' -OutputDirectory $output
    } catch {
        if ($_ -notmatch 'credential-like') { throw }
        $blocked = $true
    }
    if (-not $blocked -or (Test-Path -LiteralPath (Join-Path $output 'MiniDeploy-v2.8.2.zip'))) {
        throw 'The packager should refuse to package files containing a synthetic secret.'
    }
    Write-Output 'PASS: archive uses the committed allowlist and rejects credential-like content'
} finally {
    if (Test-Path -LiteralPath $tempPath) {
        $resolved = (Resolve-Path -LiteralPath $tempPath).Path
        if ([IO.Path]::GetDirectoryName($resolved).TrimEnd('\', '/') -ne $tempParent -or
            [IO.Path]::GetFileName($resolved) -ne $tempName) { throw 'Unexpected test cleanup directory.' }
        Remove-Item -LiteralPath $resolved -Force -Recurse
    }
}

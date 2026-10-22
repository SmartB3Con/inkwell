param(
    [string]$Checkout = 'C:\Users\world\AppData\Local\Temp\inkwell-release-h00jcnca'
)

$ErrorActionPreference = 'Stop'
$repo = 'bond-anant32/inkwell'
$workspace = Split-Path -Parent $PSScriptRoot
$publisher = Join-Path $PSScriptRoot 'publish-update.py'
$sourceConfig = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'update-source.json') -Raw | ConvertFrom-Json

function Invoke-Checked {
    param([string]$Program, [string[]]$Arguments)
    & $Program @Arguments
    if ($LASTEXITCODE -ne 0) { throw "$Program failed (exit $LASTEXITCODE). Publication stopped." }
}

function Find-Run {
    param([string]$Workflow, [string]$Commit)
    for ($attempt = 0; $attempt -lt 24; $attempt++) {
        $runs = & gh run list --repo $repo --workflow $Workflow --commit $Commit --limit 1 --json databaseId,number
        if ($LASTEXITCODE -ne 0) { throw "Couldn't read GitHub Actions runs." }
        $items = @($runs | ConvertFrom-Json)
        if ($items.Count -gt 0) { return $items[0] }
        Start-Sleep -Seconds 5
    }
    throw "No $Workflow run appeared for $Commit. Publication stopped."
}

if (!(Test-Path -LiteralPath (Join-Path $Checkout '.git'))) {
    throw "The prepared release checkout is missing: $Checkout. Ask Codex to prepare it again."
}
foreach ($program in @('gh', 'git', 'python')) { Get-Command $program -ErrorAction Stop | Out-Null }
& gh auth status
if ($LASTEXITCODE -ne 0) {
    Invoke-Checked -Program gh -Arguments @('auth', 'login', '--hostname', 'github.com', '--git-protocol', 'https', '--web', '--scopes', 'repo,workflow,gist')
}

$dirty = & git -C $Checkout status --porcelain
if ($LASTEXITCODE -ne 0 -or $dirty) { throw 'The prepared release checkout must be clean before publishing.' }
$commit = (& git -C $Checkout rev-parse HEAD).Trim()
if ($LASTEXITCODE -ne 0) { throw "Couldn't read the release commit." }

# Authorised by the owner: public repository, build the pending changes, update the existing Gist.
$visibility = (& gh repo view $repo --json visibility --jq '.visibility').Trim()
if ($LASTEXITCODE -ne 0) { throw "Couldn't read the repository visibility." }
if ($visibility -ne 'PUBLIC') {
    Invoke-Checked -Program gh -Arguments @('repo', 'edit', $repo, '--visibility', 'public', '--accept-visibility-change-consequences')
}
$visibility = (& gh repo view $repo --json visibility --jq '.visibility').Trim()
if ($LASTEXITCODE -ne 0 -or $visibility -ne 'PUBLIC') { throw 'Public visibility could not be verified.' }
Invoke-Checked -Program git -Arguments @('-C', $Checkout, '-c', 'credential.https://github.com.helper=!gh auth git-credential', 'push', 'origin', 'HEAD:main')

$build = Find-Run -Workflow 'build-ipa.yml' -Commit $commit
$checks = Find-Run -Workflow 'notability-test.yml' -Commit $commit
Invoke-Checked -Program gh -Arguments @('run', 'watch', [string]$build.databaseId, '--repo', $repo, '--exit-status')
Invoke-Checked -Program gh -Arguments @('run', 'watch', [string]$checks.databaseId, '--repo', $repo, '--exit-status')

$expected = '3.0.' + $build.number
$download = Join-Path ([System.IO.Path]::GetTempPath()) ('inkwell-download-' + [guid]::NewGuid().ToString())
New-Item -ItemType Directory -Path $download | Out-Null
Invoke-Checked -Program gh -Arguments @('release', 'download', 'latest-build', '--repo', $repo, '--pattern', 'Inkwell.ipa', '--dir', $download)
$ipa = Join-Path $download 'Inkwell.ipa'
$verify = @'
import plistlib, re, sys, zipfile
with zipfile.ZipFile(sys.argv[1]) as z:
    name = next(n for n in z.namelist() if re.fullmatch(r'Payload/[^/]+\.app/Info\.plist', n))
    info = plistlib.loads(z.read(name))
assert info['CFBundleShortVersionString'] == sys.argv[2], 'The release asset belongs to a different build'
assert info['CFBundleIdentifier'] == 'com.inkwellnotes.app.igaxcy', 'The app identifier changed'
print('Verified IPA:', info['CFBundleShortVersionString'])
'@
Invoke-Checked -Program python -Arguments @('-c', $verify, $ipa, $expected)
$localIpa = Join-Path $workspace 'Inkwell.ipa'
Copy-Item -LiteralPath $ipa -Destination $localIpa -Force
Invoke-Checked -Program python -Arguments @($publisher, $localIpa, 'Topical questions across papers, battery improvements, subject reordering, and All Notes sorting.')

$manifestText = & gh gist view $sourceConfig.gist --filename source.json
if ($LASTEXITCODE -ne 0) { throw "Couldn't verify the published Gist." }
$manifest = ($manifestText -join "`n") | ConvertFrom-Json
$published = $manifest.apps[0].versions[0]
if ($published.version -ne $expected -or $published.size -ne (Get-Item -LiteralPath $localIpa).Length) {
    throw 'Published manifest does not match the verified IPA.'
}
Write-Host "Published Inkwell $expected. In SideStore: My Apps > Inkwell > Update."
Write-Host $manifest.sourceURL

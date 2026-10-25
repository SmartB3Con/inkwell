param(
    [string]$Checkout = 'C:\Users\world\AppData\Local\Temp\inkwell-release-h00jcnca',
    [ValidatePattern('^[A-Za-z0-9_.-]+$')]
    [string]$RepositoryName = 'inkwell'
)

$ErrorActionPreference = 'Stop'
$workspace = Split-Path -Parent $PSScriptRoot

function Invoke-Checked {
    param([string]$Program, [string[]]$Arguments)
    & $Program @Arguments
    if ($LASTEXITCODE -ne 0) { throw "$Program $($Arguments -join ' ') failed (exit $LASTEXITCODE). Build stopped." }
}

function Get-CheckedText {
    param([string]$Program, [string[]]$Arguments)
    $lines = & $Program @Arguments
    if ($LASTEXITCODE -ne 0) { throw "$Program $($Arguments -join ' ') failed (exit $LASTEXITCODE). No empty response will be processed." }
    $value = [string]::Join("`n", [string[]]@($lines))
    if ([string]::IsNullOrWhiteSpace($value)) { throw "$Program returned an empty response." }
    return $value.Trim()
}

function Find-Run {
    param([string]$Workflow, [string]$Commit)
    for ($attempt = 0; $attempt -lt 24; $attempt++) {
        $runs = Get-CheckedText -Program gh -Arguments @('run', 'list', '--repo', $repo, '--workflow', $Workflow, '--commit', $Commit, '--limit', '1', '--json', 'databaseId,number')
        $parsed = ConvertFrom-Json -InputObject $runs
        # Expand the parsed array separately: Windows PowerShell can otherwise treat []
        # as one item and return an empty run with no databaseId.
        $items = @($parsed | Where-Object { $_ -and $_.databaseId -gt 0 })
        if ($items.Count -gt 0) { return $items[0] }
        if ($attempt -eq 3) {
            # Give push-triggered runs time to appear before dispatching a missing run.
            # A docs/tools-only push is excluded by the workflows' path filters.
            Write-Host "No $Workflow run for this commit; starting it on main."
            Invoke-Checked -Program gh -Arguments @('workflow', 'run', $Workflow, '--repo', $repo, '--ref', 'main') | Out-Host
        }
        Start-Sleep -Seconds 5
    }
    throw "No $Workflow run appeared for $Commit. Build stopped."
}

function Watch-Run {
    param($Run, [string]$Workflow)
    if (!$Run -or !$Run.databaseId) { throw "No valid run ID for $Workflow. Build stopped." }
    & gh run watch ([string]$Run.databaseId) --repo $repo --exit-status --interval 15
    $watchExit = $LASTEXITCODE
    if ($watchExit -eq 0) { return }

    $report = @("Repository: $repo", "Workflow: $Workflow", "Run: $($Run.databaseId)")
    # The summary includes annotations when a job cannot start, e.g. a quota limit.
    # The failed steps include Swift compile errors when the job does start.
    foreach ($viewArguments in @(
        @('run', 'view', [string]$Run.databaseId, '--repo', $repo),
        @('run', 'view', [string]$Run.databaseId, '--repo', $repo, '--log-failed')
    )) {
        try {
            $details = & gh @viewArguments 2>&1
            $detailsExit = $LASTEXITCODE
            $report += @($details | ForEach-Object { [string]$_ })
            if ($detailsExit -ne 0) { $report += "Couldn't retrieve these details (exit $detailsExit)." }
        } catch {
            $report += "Couldn't retrieve these details: $($_.Exception.Message)"
        }
    }
    $reportPath = Join-Path $workspace 'GitHub-build-failure.log'
    $report | Set-Content -LiteralPath $reportPath -Encoding UTF8
    $report | Select-String -Pattern 'error:|failed|billing|payment|quota|annotation' |
        Select-Object -First 80 | ForEach-Object { Write-Host $_.Line }
    Write-Host "Run: https://github.com/$repo/actions/runs/$($Run.databaseId)"
    throw "$Workflow did not finish successfully (exit $watchExit). Details saved to $reportPath. The existing IPA was not replaced."
}

if (!(Test-Path -LiteralPath (Join-Path $Checkout '.git'))) {
    throw "The prepared release checkout is missing: $Checkout. Ask Codex to prepare it again."
}
foreach ($program in @('gh', 'git', 'python')) { Get-Command $program -ErrorAction Stop | Out-Null }
# Diagnose name resolution before interpreting connection failures as a bad login.
# Keep existing authentication intact while GitHub is unreachable.
$githubProxy = $env:HTTPS_PROXY
if ([string]::IsNullOrWhiteSpace($githubProxy)) { $githubProxy = $env:HTTP_PROXY }
if ([string]::IsNullOrWhiteSpace($githubProxy)) { $githubProxy = $env:ALL_PROXY }
if ([string]::IsNullOrWhiteSpace($githubProxy)) {
    try {
        $githubDns = [System.Net.Dns]::GetHostAddressesAsync('api.github.com')
        if (!$githubDns.Wait(5000)) { throw 'DNS lookup timed out.' }
        if (!$githubDns.Result.Count) { throw 'DNS lookup returned no addresses.' }
    } catch {
        throw "Cannot resolve api.github.com from this session: $($_.Exception.GetBaseException().Message) GitHub upload/build is blocked by network access. Existing GitHub sign-in was left unchanged."
    }
}
& gh auth status
if ($LASTEXITCODE -ne 0) {
    Invoke-Checked -Program gh -Arguments @('auth', 'login', '--hostname', 'github.com', '--git-protocol', 'https', '--web', '--scopes', 'repo,workflow,gist')
}

$dirty = & git -C $Checkout status --porcelain
if ($LASTEXITCODE -ne 0 -or $dirty) { throw 'The prepared release checkout must be clean before uploading.' }
$commit = Get-CheckedText -Program git -Arguments @('-C', $Checkout, 'rev-parse', 'HEAD')

# Use the account actually signed into gh. The original repo and Gist are unchanged.
$login = Get-CheckedText -Program gh -Arguments @('api', 'user', '--jq', '.login')
$targetFile = Join-Path $Checkout '.git\inkwell-build-target.json'
$target = $null
if (Test-Path -LiteralPath $targetFile) {
    $target = Get-Content -LiteralPath $targetFile -Raw | ConvertFrom-Json
}
if ($target -and $target.login -eq $login) {
    $repo = [string]$target.repository
} else {
    $ownedText = Get-CheckedText -Program gh -Arguments @('repo', 'list', $login, '--limit', '1000', '--json', 'name')
    $ownedNames = @($ownedText | ConvertFrom-Json | ForEach-Object { $_.name })
    $name = $RepositoryName
    $suffix = 2
    while ($ownedNames -contains $name) {
        $name = "$RepositoryName-$suffix"
        $suffix++
    }
    $repo = "$login/$name"
    Invoke-Checked -Program gh -Arguments @('repo', 'create', $repo, '--private', '--description', 'Inkwell iPad notes app and private IPA builds')
    @{ login = $login; repository = $repo } | ConvertTo-Json | Set-Content -LiteralPath $targetFile -Encoding UTF8
}
$visibility = Get-CheckedText -Program gh -Arguments @('repo', 'view', $repo, '--json', 'visibility', '--jq', '.visibility')
if ($visibility -ne 'PRIVATE') { throw "Refusing to upload: $repo is not private." }
$remotes = & git -C $Checkout remote
if ($LASTEXITCODE -ne 0) { throw "Couldn't read the prepared checkout's remotes." }
if ($remotes -contains 'build-account') {
    Invoke-Checked -Program git -Arguments @('-C', $Checkout, 'remote', 'set-url', 'build-account', "https://github.com/$repo.git")
} else {
    Invoke-Checked -Program git -Arguments @('-C', $Checkout, 'remote', 'add', 'build-account', "https://github.com/$repo.git")
}
Write-Host "Uploading the prepared code to private repository $repo."
Invoke-Checked -Program git -Arguments @('-C', $Checkout, '-c', 'credential.https://github.com.helper=', '-c', 'credential.https://github.com.helper=!gh auth git-credential', 'push', 'build-account', 'HEAD:main')

$build = Find-Run -Workflow 'build-ipa.yml' -Commit $commit
$checks = Find-Run -Workflow 'notability-test.yml' -Commit $commit
Watch-Run -Run $build -Workflow 'Build Inkwell app (.ipa)'
Watch-Run -Run $checks -Workflow 'Simulator checks'

$expected = '3.1.' + $build.number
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
Invoke-Checked -Program python -Arguments @((Join-Path $PSScriptRoot 'publish-update.py'), $localIpa, "Inkwell $expected")
Write-Host "Built and verified Inkwell $expected in private repository $repo."
Write-Host "Saved: $localIpa"
Write-Host 'In SideStore: refresh the Inkwell source, then My Apps > Update.'
Write-Host "Private build: https://github.com/$repo/actions/runs/$($build.databaseId)"

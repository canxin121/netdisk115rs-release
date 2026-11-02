param([string]$InstallerPath = (Join-Path $PSScriptRoot '..\install.ps1'))
$ErrorActionPreference = 'Stop'

# Parse declarations without executing the installer (including its administrator check).
$tokens = $null
$parseErrors = $null
$installerAst = [Management.Automation.Language.Parser]::ParseFile(
    (Resolve-Path $InstallerPath).Path, [ref]$tokens, [ref]$parseErrors)
if ($parseErrors.Count -ne 0) { throw 'Installer has PowerShell parse errors' }
$resolvers = @($installerAst.FindAll({
    param($node)
    $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Resolve-LatestReleaseTag'
}, $true))
if ($resolvers.Count -ne 1) { throw 'Expected exactly one release resolver' }
. ([scriptblock]::Create($resolvers[0].Extent.Text))

$script:MockJson = ''
$script:MockFailure = $false
$script:RequestCount = 0
function Invoke-RestMethod {
    [CmdletBinding()]
    param([Uri]$Uri, [string]$Method, [hashtable]$Headers)
    if ($Uri.AbsoluteUri -cne 'https://api.github.com/repos/example/releases/releases?per_page=1' -or $Method -ne 'Get') {
        throw 'Unexpected API request'
    }
    if ($Headers.ContainsKey('Authorization')) { throw 'The public release lookup must be anonymous' }
    $script:RequestCount++
    if ($script:MockFailure) { throw 'Mock GitHub request failed' }
    # Invoke-RestMethod emits JSON arrays as one pipeline object.
    $decoded = ConvertFrom-Json -InputObject $script:MockJson -NoEnumerate
    $PSCmdlet.WriteObject($decoded, $false)
}

$script:TestCount = 0
function Test-ReleaseResolution {
    param([string]$Label, [string]$Json, [string]$Expected = '', [switch]$RequestFails)
    $script:MockJson = $Json
    $script:MockFailure = $RequestFails.IsPresent
    $script:RequestCount = 0
    $actual = $null
    $failure = $null
    try { $actual = Resolve-LatestReleaseTag -Repository 'example/releases' } catch { $failure = $_ }
    if ($script:RequestCount -ne 1) { throw "${Label}: expected one API lookup" }
    if ($Expected) {
        if ($null -ne $failure -or $actual -cne $Expected) { throw "${Label}: unexpected result: $actual $failure" }
    } else {
        if ($null -eq $failure -or $null -ne $actual) { throw "${Label}: invalid release was accepted: $actual" }
        if ($failure.Exception.Message -notlike '*-Version*') { throw "${Label}: missing explicit-version guidance" }
    }
    $script:TestCount++
}

Test-ReleaseResolution 'compact beta1' '[{"tag_name":"v0.1.0-beta1","draft":false,"prerelease":true}]' 'v0.1.0-beta1'
$prettyBetaJson = @'
[
  {
    "draft": false,
    "author": {"login": "tester", "id": 1},
    "assets": [{"name": "a.tar.gz", "size": 2}],
    "tag_name": "v0.1.0-beta2",
    "body": "Release notes\nwith unicode \u4e2d and escaped slash \/"
  }
]
'@
Test-ReleaseResolution 'pretty beta2' $prettyBetaJson 'v0.1.0-beta2'
Test-ReleaseResolution 'stable' '[{"tag_name":"v0.1.0","draft":false,"prerelease":false}]' 'v0.1.0'
Test-ReleaseResolution 'unprefixed beta' '[{"tag_name":"0.1.0-beta2","draft":false}]' '0.1.0-beta2'
Test-ReleaseResolution 'escaped body and nested decoys' '[{"body":"\"tag_name\":\"v9.9.9\",\"draft\":false} ] \\","author":{"tag_name":"v8.8.8","draft":false},"tag_name":"v0.1.0-beta2","draft":false}]' 'v0.1.0-beta2'
Test-ReleaseResolution 'empty releases' '[]'
Test-ReleaseResolution 'API failure with plausible body' '[{"tag_name":"v0.1.0-beta1","draft":false}]' -RequestFails
Test-ReleaseResolution 'API error object' '{"message":"API rate limit exceeded"}'
Test-ReleaseResolution 'draft release' '[{"tag_name":"v0.1.0-beta1","draft":true}]'
Test-ReleaseResolution 'missing draft' '[{"tag_name":"v0.1.0-beta1"}]'
Test-ReleaseResolution 'string draft' '[{"tag_name":"v0.1.0-beta1","draft":"false"}]'
Test-ReleaseResolution 'body-only decoys' '[{"body":"\"tag_name\":\"v0.1.0-beta1\",\"draft\":false"}]'
Test-ReleaseResolution 'nested-only decoys' '[{"author":{"tag_name":"v0.1.0-beta1","draft":false}}]'
Test-ReleaseResolution 'path traversal tag' '[{"tag_name":"../../private","draft":false}]'
Test-ReleaseResolution 'command substitution tag' '[{"tag_name":"$(touch /tmp/never-run)","draft":false}]'
Test-ReleaseResolution 'newline tag' '[{"tag_name":"v0.1.0-beta1\n","draft":false}]'
Test-ReleaseResolution 'beta zero' '[{"tag_name":"v0.1.0-beta0","draft":false}]'
Test-ReleaseResolution 'beta leading zero' '[{"tag_name":"v0.1.0-beta01","draft":false}]'
Test-ReleaseResolution 'other prerelease' '[{"tag_name":"v0.1.0-rc1","draft":false}]'
Test-ReleaseResolution 'invalid JSON literal' '[{"tag_name":"v0.1.0-beta1","draft":tru}]'
Test-ReleaseResolution 'multiple releases' '[{"tag_name":"v0.1.0-beta1","draft":false},{"tag_name":"v0.5.0","draft":false}]'

Write-Host "PASS: $script:TestCount release-resolution fixtures; only the helper ran, all HTTP calls were mocked."

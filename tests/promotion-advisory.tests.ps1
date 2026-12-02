$ErrorActionPreference = 'Stop'
$actionPath = Join-Path $PSScriptRoot '..\actions\nuget-promotion-checks'
$definition = Get-Content -LiteralPath (Join-Path $actionPath 'action.yml') -Raw
$sections = $definition -split '(?m)^    - name: '
$audit = @($sections | Where-Object { $_ -match '^Audit dependencies' })
$report = @($sections | Where-Object { $_ -match '^Report dependency audit' })
$validation = @($sections | Where-Object { $_ -match '^Validate original packages' })
if ($audit.Count -ne 1 -or $audit[0] -notmatch 'continue-on-error: true' -or $validation.Count -ne 1 -or $validation[0] -match 'continue-on-error:') {
	throw 'Only the dependency audit must be non-blocking.'
}
function Get-RunScript([string] $Section) {
	$match = [regex]::Match($Section, '(?s)      run: \|\r?\n(.*)')
	if (-not $match.Success) { throw 'Missing composite action script.' }
	return [scriptblock]::Create(($match.Groups[1].Value -replace '(?m)^        ', ''))
}
$auditScript = Get-RunScript $audit[0]
$reportScript = Get-RunScript $report[0]
$temporaryDirectory = Join-Path ([System.IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())
New-Item -ItemType Directory -Path $temporaryDirectory | Out-Null
$variables = @('PROMOTION_SOLUTION', 'PROMOTION_ACTION_PATH', 'GITHUB_STEP_SUMMARY', 'AUDIT_OUTCOME')
$originalEnvironment = @{}
foreach ($name in $variables) { $originalEnvironment[$name] = [Environment]::GetEnvironmentVariable($name) }

function dotnet {
	$global:LASTEXITCODE = 0
	if ($args[0] -eq 'restore') {
		Write-Output 'Mock restore output'
		if ($script:scenario -eq 'restore-error') { $global:LASTEXITCODE = 5 }
		return
	}
	if ($script:scenario -eq 'query-error') {
		$global:LASTEXITCODE = 6
		return
	}
	if ($script:scenario -eq 'malformed') { Write-Output 'not json'; return }
	if ($script:scenario -eq 'audit-error') {
		Write-Output '{"version":1,"projects":[{"path":"Library.csproj"}],"logs":[{"level":"Error","message":"Source <unavailable>"}]}'
		return
	}
	if ($script:scenario -in @('Low', 'Moderate', 'High', 'Critical')) {
		Write-Output ('{"version":1,"projects":[{"path":"Library.csproj","frameworks":[{"transitivePackages":[{"id":"Example","resolvedVersion":"1.0","vulnerabilities":[{"severity":"' + $script:scenario + '","advisoryurl":"https://example.invalid/advisory"}]}]}]}]}')
		return
	}
	Write-Output '{"version":1,"projects":[{"path":"Library.csproj"}]}'
}

Push-Location $temporaryDirectory
try {
	$env:PROMOTION_SOLUTION = 'Library.sln'
	$env:PROMOTION_ACTION_PATH = (Resolve-Path $actionPath).Path
	New-Item -ItemType Directory -Path 'promotion-reports' | Out-Null
	foreach ($script:scenario in @('clean', 'Low', 'Moderate', 'High', 'Critical', 'restore-error', 'query-error', 'audit-error', 'malformed')) {
		$failed = $false
		try { & $auditScript | Out-Null } catch { $failed = $true }
		if ($failed -ne ($script:scenario -ne 'clean')) { throw "Wrong audit outcome: $script:scenario" }
		$env:AUDIT_OUTCOME = 'success'
		if ($failed) { $env:AUDIT_OUTCOME = 'failure' }
		$env:GITHUB_STEP_SUMMARY = Join-Path $temporaryDirectory "$script:scenario-summary.md"
		$output = @(& $reportScript)
		$summary = Get-Content -LiteralPath $env:GITHUB_STEP_SUMMARY -Raw
		if ($summary -notmatch 'do not block promotion') { throw 'Missing advisory policy in summary.' }
		if ($failed -and ($output -join "`n") -notmatch '::warning') { throw 'Missing audit warning annotation.' }
		if ($failed -and $summary -match 'Dependency audit passed') { throw 'Audit error incorrectly reported as clean.' }
		if ($script:scenario -in @('Low', 'Moderate', 'High', 'Critical') -and $summary -notmatch "Example 1.0: $script:scenario") { throw 'Missing vulnerability details.' }
		if ($script:scenario -eq 'audit-error' -and $summary -notmatch 'Source &lt;unavailable&gt;') { throw 'Audit summary was not HTML-escaped.' }
	}
	Write-Output 'All advisory audit scenarios reported without blocking promotion.'
}
finally {
	Pop-Location
	foreach ($name in $variables) { [Environment]::SetEnvironmentVariable($name, $originalEnvironment[$name]) }
	Remove-Item -LiteralPath $temporaryDirectory -Recurse -Force
}

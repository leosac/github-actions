$ErrorActionPreference = 'Stop'
$script = Join-Path $PSScriptRoot '..\actions\test-summary\write-test-summary.ps1'
$temporaryDirectory = Join-Path ([System.IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())
New-Item -ItemType Directory -Path $temporaryDirectory | Out-Null

function Assert-Contains([string] $Text, [string] $Expected) {
	if (-not $Text.Contains($Expected)) {
		throw "Expected summary to contain: $Expected"
	}
}

function Assert-Fails([scriptblock] $Action) {
	$failed = $false
	try {
		& $Action
	}
	catch {
		$failed = $true
	}
	if (-not $failed) {
		throw 'Expected an explicit failure.'
	}
}

try {
	$summaryPath = Join-Path $temporaryDirectory 'summary.md'
	$resultsDirectory = Join-Path $temporaryDirectory 'results'
	New-Item -ItemType Directory -Path $resultsDirectory | Out-Null
	Assert-Fails { & $script -ResultsDirectory $resultsDirectory -SummaryPath $summaryPath }
	Assert-Fails { & $script -ResultsDirectory (Join-Path $temporaryDirectory 'missing') -SummaryPath $summaryPath }

	$passingReport = @'
<TestRun xmlns="http://microsoft.com/schemas/VisualStudio/TeamTest/2010">
  <Results><UnitTestResult testName="Passing" outcome="Passed" /></Results>
  <ResultSummary><Counters total="2" passed="1" failed="0" notExecuted="1" /></ResultSummary>
</TestRun>
'@
	$passingPath = Join-Path $resultsDirectory 'passing.trx'
	Set-Content -LiteralPath $passingPath -Value $passingReport
	& $script -ResultsDirectory $resultsDirectory -SummaryPath $summaryPath
	$summary = Get-Content -LiteralPath $summaryPath -Raw
	Assert-Contains $summary '**1/2 tests passed** | Failed: 0 | Not executed: 1'
	if ($summary.Contains('### Failed tests')) {
		throw 'Passing report must not include a failures section.'
	}

	$nestedDirectory = Join-Path $resultsDirectory 'net10'
	New-Item -ItemType Directory -Path $nestedDirectory | Out-Null
	$failedReport = @'
<TestRun xmlns="http://microsoft.com/schemas/VisualStudio/TeamTest/2010">
  <Results>
	<UnitTestResult testName="&lt;script&gt;bad&lt;/script&gt;" outcome="Failed">
	  <Output><ErrorInfo><Message>Expected &lt;value&gt; &amp; actual</Message></ErrorInfo></Output>
	</UnitTestResult>
	<UnitTestResult testName="No message" outcome="Failed" />
  </Results>
  <ResultSummary><Counters total="3" passed="1" failed="2" notExecuted="0" /></ResultSummary>
</TestRun>
'@
	Set-Content -LiteralPath (Join-Path $nestedDirectory 'failed.trx') -Value $failedReport
	Set-Content -LiteralPath $summaryPath -Value 'Existing job summary'
	& $script -ResultsDirectory $resultsDirectory -SummaryPath $summaryPath
	$summary = Get-Content -LiteralPath $summaryPath -Raw
	Assert-Contains $summary 'Existing job summary'
	Assert-Contains $summary '**2/5 tests passed** | Failed: 2 | Not executed: 1'
	Assert-Contains $summary 'TRX reports: 2'
	Assert-Contains $summary '### Failed tests'
	Assert-Contains $summary '&lt;script&gt;bad&lt;/script&gt;'
	Assert-Contains $summary 'Expected &lt;value&gt; &amp; actual'
	Assert-Contains $summary 'No message'
	if ($summary.Contains('<script>')) {
		throw 'Unescaped test output in summary.'
	}

	$mergedDirectory = Join-Path $resultsDirectory 'merged'
	New-Item -ItemType Directory -Path $mergedDirectory | Out-Null
	Set-Content -LiteralPath (Join-Path $mergedDirectory 'merged-run.trx') -Value $passingReport
	Set-Content -LiteralPath $summaryPath -Value ''
	& $script -ResultsDirectory $resultsDirectory -SummaryPath $summaryPath
	$summary = Get-Content -LiteralPath $summaryPath -Raw
	Assert-Contains $summary '**2/5 tests passed** | Failed: 2 | Not executed: 1'
	Assert-Contains $summary 'TRX reports: 2'

	$mergedOnlyDirectory = Join-Path $temporaryDirectory 'merged-only'
	$mergedOnlyReports = Join-Path $mergedOnlyDirectory 'merged'
	New-Item -ItemType Directory -Path $mergedOnlyReports | Out-Null
	Set-Content -LiteralPath (Join-Path $mergedOnlyReports 'merged-run.trx') -Value $failedReport
	Set-Content -LiteralPath $summaryPath -Value ''
	& $script -ResultsDirectory $mergedOnlyDirectory -SummaryPath $summaryPath
	$summary = Get-Content -LiteralPath $summaryPath -Raw
	Assert-Contains $summary '**1/3 tests passed** | Failed: 2 | Not executed: 0'
	Assert-Contains $summary 'TRX reports: 1'

	$invalidDirectory = Join-Path $temporaryDirectory 'invalid'
	New-Item -ItemType Directory -Path $invalidDirectory | Out-Null
	$invalidPath = Join-Path $invalidDirectory 'invalid.trx'
	foreach ($invalidReport in @(
		'<TestRun>',
		'<TestRun xmlns="http://microsoft.com/schemas/VisualStudio/TeamTest/2010" />',
		$passingReport.Replace('passed="1"', 'passed="invalid"'),
		$passingReport.Replace('total="2"', 'total="-1"')
	)) {
		Set-Content -LiteralPath $invalidPath -Value $invalidReport
		Assert-Fails { & $script -ResultsDirectory $invalidDirectory -SummaryPath $summaryPath }
	}
	Write-Output 'All test-summary checks passed.'
}
finally {
	Remove-Item -LiteralPath $temporaryDirectory -Recurse -Force
}

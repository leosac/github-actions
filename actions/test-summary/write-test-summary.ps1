param(
	[Parameter(Mandatory = $true)]
	[string] $ResultsDirectory,
	[Parameter(Mandatory = $true)]
	[string] $SummaryPath
)

$ErrorActionPreference = 'Stop'
$reports = @(Get-ChildItem -LiteralPath $ResultsDirectory -Filter '*.trx' -File -Recurse | Sort-Object FullName)
if ($reports.Count -eq 0) {
	throw "No TRX reports found in: $ResultsDirectory"
}

# MTP post-processing retains the originals alongside its merged report.
$mergedDirectory = Join-Path (Get-Item -LiteralPath $ResultsDirectory).FullName 'merged'
$originalReports = @($reports | Where-Object {
	-not $_.FullName.StartsWith($mergedDirectory + [System.IO.Path]::DirectorySeparatorChar, [System.StringComparison]::Ordinal)
})
if ($originalReports.Count -gt 0) { $reports = $originalReports }

$total = 0
$passed = 0
$failed = 0
$notExecuted = 0
$failureDetails = [System.Collections.Generic.List[string]]::new()
foreach ($report in $reports) {
	[xml] $results = Get-Content -LiteralPath $report.FullName -Raw
	$namespace = [System.Xml.XmlNamespaceManager]::new($results.NameTable)
	$namespace.AddNamespace('trx', 'http://microsoft.com/schemas/VisualStudio/TeamTest/2010')
	$counters = $results.SelectSingleNode('/trx:TestRun/trx:ResultSummary/trx:Counters', $namespace)
	if ($null -eq $counters) {
		throw "Test counters not found in TRX report: $($report.FullName)"
	}

	foreach ($attribute in @('total', 'passed', 'failed', 'notExecuted')) {
		$value = 0
		if (-not [int]::TryParse($counters.GetAttribute($attribute), [ref] $value) -or $value -lt 0) {
			throw "Invalid '$attribute' counter in TRX report: $($report.FullName)"
		}
	}
	$total += [int] $counters.GetAttribute('total')
	$passed += [int] $counters.GetAttribute('passed')
	$failed += [int] $counters.GetAttribute('failed')
	$notExecuted += [int] $counters.GetAttribute('notExecuted')

	$failures = $results.SelectNodes('/trx:TestRun/trx:Results/trx:UnitTestResult[@outcome="Failed"]', $namespace)
	foreach ($failure in $failures) {
		$name = [System.Net.WebUtility]::HtmlEncode($failure.GetAttribute('testName'))
		$messageNode = $failure.SelectSingleNode('trx:Output/trx:ErrorInfo/trx:Message', $namespace)
		$failureDetails.Add('')
		$failureDetails.Add("<details><summary>$name</summary>")
		if ($null -ne $messageNode -and $messageNode.InnerText) {
			$message = [System.Net.WebUtility]::HtmlEncode($messageNode.InnerText)
			$failureDetails.Add("<pre>$message</pre>")
		}
		$failureDetails.Add('</details>')
	}
}

$summary = [System.Collections.Generic.List[string]]::new()
$summary.Add('## Test results')
$summary.Add('')
$summary.Add("**$passed/$total tests passed** | Failed: $failed | Not executed: $notExecuted")
$summary.Add('')
$summary.Add("TRX reports: $($reports.Count). Counts include each target-framework run.")
if ($failureDetails.Count -gt 0) {
	$summary.Add('')
	$summary.Add('### Failed tests')
	$summary.AddRange($failureDetails)
}

$summary | Add-Content -LiteralPath $SummaryPath -Encoding utf8

param(
	[Parameter(Mandatory = $true)]
	[string] $ReportPath
)

$ErrorActionPreference = 'Stop'
$report = Get-Content -LiteralPath $ReportPath -Raw | ConvertFrom-Json
if ($null -eq $report -or $report.version -ne 1 -or $null -eq $report.projects -or @($report.projects).Count -eq 0) {
	throw 'Missing projects or unsupported NuGet audit report version.'
}
$problems = [System.Collections.Generic.List[string]]::new()
foreach ($log in @($report.logs)) {
	if ($log -and $log.level -ne 'Information') {
		$problems.Add("NuGet audit: $($log.message)")
	}
}
foreach ($project in $report.projects) {
	foreach ($log in @($project.logs)) {
		if ($log -and $log.level -ne 'Information') {
			$problems.Add("NuGet audit: $($log.message)")
		}
	}
	if (-not $project.path) {
		$problems.Add('Audit report contains a project without a path.')
	}
	foreach ($framework in $project.frameworks) {
		foreach ($package in @($framework.topLevelPackages) + @($framework.transitivePackages)) {
			foreach ($vulnerability in @($package.vulnerabilities)) {
				if ($vulnerability) {
					$problems.Add("$($package.id) $($package.resolvedVersion): $($vulnerability.severity) $($vulnerability.advisoryurl)")
				}
			}
		}
	}
}
if ($problems.Count -gt 0) {
	throw ("Dependency audit findings (advisory):`n" + ($problems -join "`n"))
}
Write-Output 'Dependency audit passed: no known vulnerabilities in direct or transitive dependencies.'

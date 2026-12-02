$ErrorActionPreference = 'Stop'
$action = Join-Path $PSScriptRoot '..\actions\nuget-promotion-checks'
$temporaryDirectory = Join-Path ([System.IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())
New-Item -ItemType Directory -Path $temporaryDirectory | Out-Null

function Assert-Fails([scriptblock] $Action) {
	$failed = $false
	try { & $Action } catch { $failed = $true }
	if (-not $failed) { throw 'Expected an explicit promotion failure.' }
}

try {
	$reportPath = Join-Path $temporaryDirectory 'audit.json'
	$auditScript = Join-Path $action 'check-audit.ps1'
	'{"version":1,"projects":[{"path":"Library.csproj"}]}' | Set-Content -LiteralPath $reportPath
	& $auditScript -ReportPath $reportPath
	foreach ($report in @(
		'{"version":1,"projects":[]}',
		'{"version":1}',
		'null',
		'{"version":2,"projects":[{"path":"Library.csproj"}]}',
		'{"version":1,"projects":[{}]}',
		'{"version":1,"projects":[{"path":"Library.csproj"}],"logs":[{"level":"Error","message":"Source unavailable"}]}',
		'{"version":1,"projects":[{"path":"Library.csproj","logs":[{"level":"Warning","message":"Incomplete audit"}]}]}',
		'{"version":1,"projects":[{"path":"Library.csproj","frameworks":[{"topLevelPackages":[{"id":"Direct","resolvedVersion":"1.0","vulnerabilities":[{"severity":"Low"}]}]}]}]}',
		'{"version":1,"projects":[{"path":"Library.csproj","frameworks":[{"transitivePackages":[{"id":"Transitive","resolvedVersion":"1.0","vulnerabilities":[{"severity":"Critical"}]}]}]}]}',
		'invalid json'
	)) {
		$report | Set-Content -LiteralPath $reportPath
		Assert-Fails { & $auditScript -ReportPath $reportPath }
	}

	Add-Type -AssemblyName System.IO.Compression.FileSystem
	$packages = Join-Path $temporaryDirectory 'packages'
	$reports = Join-Path $temporaryDirectory 'reports'
	New-Item -ItemType Directory -Path $packages | Out-Null
	$packageScript = Join-Path $action 'check-packages.ps1'
	Assert-Fails { & $packageScript -PackagesDirectory $packages -Repository 'leosac/example' -ReportDirectory $reports }
	$nuspecDirectory = Join-Path $temporaryDirectory 'nuspec'
	New-Item -ItemType Directory -Path $nuspecDirectory | Out-Null
	$nuspec = '<package xmlns="http://schemas.microsoft.com/packaging/2013/05/nuspec.xsd"><metadata><id>Example</id><version>1.0.0</version><repository type="git" url="https://github.com/leosac/example.git" /></metadata></package>'
	Set-Content -LiteralPath (Join-Path $nuspecDirectory 'Example.nuspec') -Value $nuspec
	$packagePath = Join-Path $packages 'Example.1.0.0.nupkg'
	[System.IO.Compression.ZipFile]::CreateFromDirectory($nuspecDirectory, $packagePath)
	& $packageScript -PackagesDirectory $packages -Repository 'leosac/example' -ReportDirectory $reports
	$manifest = @(Get-Content -LiteralPath (Join-Path $reports 'packages.json') -Raw | ConvertFrom-Json)
	if ($manifest.Count -ne 1 -or $manifest[0].id -ne 'Example' -or $manifest[0].sha256 -ne (Get-FileHash $packagePath -Algorithm SHA256).Hash) { throw 'Incorrect package manifest.' }
	Assert-Fails { & $packageScript -PackagesDirectory $packages -Repository 'leosac/other' -ReportDirectory $reports }
	$nested = Join-Path $packages 'nested'
	New-Item -ItemType Directory -Path $nested | Out-Null
	Copy-Item -LiteralPath $packagePath -Destination $nested
	Assert-Fails { & $packageScript -PackagesDirectory $packages -Repository 'leosac/example' -ReportDirectory $reports }
	Remove-Item -LiteralPath (Join-Path $nested 'Example.1.0.0.nupkg')
	Move-Item -LiteralPath $packagePath -Destination (Join-Path $packages 'Wrong.1.0.0.nupkg')
	Assert-Fails { & $packageScript -PackagesDirectory $packages -Repository 'leosac/example' -ReportDirectory $reports }
	$spoofedPackages = Join-Path $temporaryDirectory 'spoofed-packages'
	New-Item -ItemType Directory -Path $spoofedPackages | Out-Null
	$nuspec.Replace('example.git', 'exa.gitmple.git') | Set-Content -LiteralPath (Join-Path $nuspecDirectory 'Example.nuspec')
	[System.IO.Compression.ZipFile]::CreateFromDirectory($nuspecDirectory, (Join-Path $spoofedPackages 'Example.1.0.0.nupkg'))
	Assert-Fails { & $packageScript -PackagesDirectory $spoofedPackages -Repository 'leosac/example' -ReportDirectory $reports }
	Write-Output 'All promotion package/audit checks passed.'
}
finally {
	Remove-Item -LiteralPath $temporaryDirectory -Recurse -Force
}

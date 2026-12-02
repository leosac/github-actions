$ErrorActionPreference = 'Stop'
$workflow = Get-Content -LiteralPath (Join-Path $PSScriptRoot '..\.github\workflows\dotnet-library.yml') -Raw
if ($workflow -notmatch '(?s)test-runner:.*?default: vstest' -or $workflow -notmatch 'TEST_RUNNER: \$\{\{ inputs.test-runner \}\}') {
	throw 'Runner selection must default to VSTest and reach the test step.'
}
foreach ($pattern in @('TestResults/**/*.trx', 'TestResults/**/coverage.cobertura*.xml', 'TestResults/**/coverage.opencover*.xml')) {
	if (-not $workflow.Contains($pattern)) { throw "Missing report artifact pattern: $pattern" }
}
$sections = $workflow -split '(?m)^      - name: '
$testStep = @($sections | Where-Object { $_ -match '^Test and collect coverage' })[0]
$match = [regex]::Match($testStep, '(?s)        run: \|\r?\n(.*)')
if (-not $match.Success) { throw 'Missing test invocation script.' }
$testScript = $match.Groups[1].Value -replace '(?m)^          ', ''
$commonArguments = @('--configuration', 'Release', '--no-build', '--no-restore', '--verbosity', 'normal', '--results-directory', 'TestResults')
$scenarios = @(
	@{ runner = 'vstest'; target = 'Product.sln'; settings = ''; code = 0 },
	@{ runner = 'vstest'; target = 'tests/Library.Tests.csproj'; settings = 'coverage settings.runsettings'; code = 0 },
	@{ runner = 'vstest'; target = 'Product.sln'; settings = ''; code = 7 },
	@{ runner = 'mtp'; target = 'Product.sln'; settings = ''; code = 0 },
	@{ runner = 'mtp'; target = 'Product.slnx'; settings = ''; code = 0 },
	@{ runner = 'mtp'; target = 'tests/Library.Tests.csproj'; settings = ''; code = 0 },
	@{ runner = 'mtp'; target = 'Product.sln'; settings = ''; code = 7 },
	@{ runner = 'mtp'; target = 'Product.sln'; settings = 'coverage.runsettings'; code = 0; error = 'test-settings is VSTest-only' },
	@{ runner = 'invalid'; target = 'Product.sln'; settings = ''; code = 0; error = 'Unsupported test-runner' }
)
$temporaryDirectory = Join-Path ([System.IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())
New-Item -ItemType Directory -Path $temporaryDirectory | Out-Null
try {
	foreach ($scenario in $scenarios) {
		$log = Join-Path $temporaryDirectory 'arguments.json'
		if (Test-Path -LiteralPath $log) { Remove-Item -LiteralPath $log }
		$mock = @"
`$env:TEST_RUNNER = '$($scenario.runner)'
`$env:TEST_TARGET_PATH = '$($scenario.target)'
`$env:TEST_SETTINGS_PATH = '$($scenario.settings)'
function dotnet {
	ConvertTo-Json -InputObject @(`$args) | Set-Content -LiteralPath '$log'
	`$global:LASTEXITCODE = $($scenario.code)
}
$testScript
"@
		$startInfo = [System.Diagnostics.ProcessStartInfo]::new()
		$startInfo.FileName = (Get-Process -Id $PID).Path
		$encodedCommand = [Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes($mock))
		$startInfo.Arguments = "-NoProfile -NonInteractive -EncodedCommand $encodedCommand"
		$startInfo.UseShellExecute = $false
		$startInfo.RedirectStandardOutput = $true
		$startInfo.RedirectStandardError = $true
		$process = [System.Diagnostics.Process]::Start($startInfo)
		try {
			$stdout = $process.StandardOutput.ReadToEndAsync()
			$stderr = $process.StandardError.ReadToEndAsync()
			$process.WaitForExit()
			$output = $stdout.Result + $stderr.Result
			$exitCode = $process.ExitCode
		}
		finally { $process.Dispose() }
		if ($scenario.error) {
			if ($exitCode -eq 0 -or (Test-Path -LiteralPath $log) -or $output -notmatch [regex]::Escape($scenario.error)) {
				throw "Invalid runner configuration was not explicitly rejected: $output"
			}
			continue
		}
		if ($exitCode -ne $scenario.code) { throw "Test exit code was not preserved: $output" }
		$actual = Get-Content -LiteralPath $log -Raw | ConvertFrom-Json
		if ($scenario.runner -eq 'vstest') {
			$expected = @('test', $scenario.target) + $commonArguments + @('--collect:XPlat Code Coverage', '--logger', 'trx')
			if ($scenario.settings) { $expected += @('--settings', $scenario.settings) }
		}
		else {
			$targetOption = '--solution'
			if ($scenario.target.EndsWith('.csproj')) { $targetOption = '--project' }
			$expected = @('test', $targetOption, $scenario.target) + $commonArguments + @('--coverlet', '--coverlet-output-format', 'cobertura', '--report-trx')
		}
		if (($actual -join "`n") -cne ($expected -join "`n")) {
			throw "Incorrect $($scenario.runner) invocation. Expected: $expected; actual: $actual"
		}
	}
	Write-Output 'VSTest and MTP argument, report artifact, invalid configuration and failure propagation checks passed.'
}
finally { Remove-Item -LiteralPath $temporaryDirectory -Recurse -Force }

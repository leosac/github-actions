$ErrorActionPreference = 'Stop'
$workflow = Get-Content -LiteralPath (Join-Path $PSScriptRoot '..\.github\workflows\promote-release.yml') -Raw
$publish = Get-Content -LiteralPath (Join-Path $PSScriptRoot '..\actions\publish-release\action.yml') -Raw
if ($workflow -match 'secrets\.NUGET_API_KEY' -or $workflow -match 'id-token: write' -or $publish -match 'secrets\.NUGET_API_KEY') {
	throw 'Only the caller-owned publishing job may request OIDC; stored API keys must not be used.'
}
if ($publish -notmatch '(?s)nuget-user:.*?required: true' -or $publish -notmatch 'uses: NuGet/login@v1' -or $publish -notmatch 'user: \$\{\{ inputs.nuget-user \}\}' -or $publish -notmatch 'NUGET_API_KEY: \$\{\{ steps.nuget-login.outputs.NUGET_API_KEY \}\}') {
	throw 'Missing Trusted Publishing input, login or temporary key wiring.'
}
$sections = $publish -split '(?m)^    - name: '
$push = @($sections | Where-Object { $_ -match '^Verify hashes and publish' })[0]
$match = [regex]::Match($push, '(?s)      run: \|\r?\n(.*)')
if (-not $match.Success) { throw 'Missing publish script.' }
$pushScript = $match.Groups[1].Value -replace '(?m)^        ', ''
if ($publish.IndexOf('uses: NuGet/login@v1') -gt $publish.IndexOf('name: Verify hashes and publish')) { throw 'Login must precede publication.' }
$temporaryDirectory = Join-Path ([System.IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())
New-Item -ItemType Directory -Path $temporaryDirectory | Out-Null
try {
	foreach ($scenario in @('valid', 'missing-key', 'tampered', 'push-failed')) {
		$directory = Join-Path $temporaryDirectory $scenario
		$packages = Join-Path $directory 'promotion-packages'
		$reports = Join-Path $directory 'promotion-reports'
		New-Item -ItemType Directory -Path $packages, $reports | Out-Null
		$manifest = @()
		foreach ($name in @('One.1.0.nupkg', 'Two.1.0.nupkg')) {
			$file = Join-Path $packages $name
			Set-Content -LiteralPath $file -Value $name
			$manifest += @{ filename = $name; sha256 = (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash }
		}
		ConvertTo-Json -InputObject $manifest | Set-Content -LiteralPath (Join-Path $reports 'packages.json')
		if ($scenario -eq 'tampered') { Set-Content -LiteralPath (Join-Path $packages 'Two.1.0.nupkg') -Value 'Changed' }
		$key = 'fake-temporary-key'
		if ($scenario -eq 'missing-key') { $key = '' }
		$failure = 0
		if ($scenario -eq 'push-failed') { $failure = 7 }
		$mock = @"
`$env:NUGET_API_KEY = '$key'
function dotnet {
	[System.IO.File]::AppendAllText((Join-Path (Get-Location) 'pushes.log'), (`$args[2] + [Environment]::NewLine))
	`$global:LASTEXITCODE = $failure
}
$pushScript
"@
		$startInfo = [System.Diagnostics.ProcessStartInfo]::new()
		$startInfo.FileName = (Get-Process -Id $PID).Path
		$encodedCommand = [Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes($mock))
		$startInfo.Arguments = "-NoProfile -NonInteractive -EncodedCommand $encodedCommand"
		$startInfo.WorkingDirectory = $directory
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
		$pushCount = 0
		$log = Join-Path $directory 'pushes.log'
		if (Test-Path -LiteralPath $log) { $pushCount = @(Get-Content -LiteralPath $log).Count }
		if ($scenario -eq 'valid') {
			if ($exitCode -ne 0 -or $pushCount -ne 2) { throw "Temporary key publication failed: $output" }
		}
		elseif ($scenario -eq 'push-failed') {
			if ($exitCode -ne 7 -or $pushCount -ne 1) { throw 'Push failure must stop subsequent publication.' }
		}
		elseif ($exitCode -eq 0 -or $pushCount -ne 0) { throw "Missing key or integrity failure allowed publication: $scenario" }
	}
	Write-Output 'Trusted Publishing wiring and offline publication checks passed.'
}
finally { Remove-Item -LiteralPath $temporaryDirectory -Recurse -Force }

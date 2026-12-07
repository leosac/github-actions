$ErrorActionPreference = 'Stop'
$root = Join-Path ([System.IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())
$build = Join-Path $root 'build'
$output = Join-Path $root 'output'
$copy = Join-Path (Join-Path (Join-Path $PSScriptRoot '..') 'actions\package-deliverables') 'copy-installers.ps1'
try {
	foreach ($culture in @('en-US', 'fr-FR')) {
		$directory = Join-Path $build "setup\$culture"
		New-Item -ItemType Directory -Path $directory -Force | Out-Null
		Set-Content -LiteralPath (Join-Path $directory 'setup.msi') -Value $culture
	}
	& $copy -BuildDirectory $build -OutputDirectory $output | Out-Null
	foreach ($culture in @('en-US', 'fr-FR')) {
		$actual = Get-Content -LiteralPath (Join-Path $output "setup-$culture.msi") -Raw
		if ($actual.Trim() -ne $culture) { throw "Incorrect installer content for $culture" }
	}
	$other = Join-Path $build 'other'
	New-Item -ItemType Directory -Path $other | Out-Null
	Set-Content -LiteralPath (Join-Path $other 'setup.msi') -Value 'other'
	$failed = $false
	try { & $copy -BuildDirectory $build -OutputDirectory (Join-Path $root 'duplicate') | Out-Null }
	catch { if ($_.Exception.Message -notmatch 'Duplicate installer file name') { throw }; $failed = $true }
	if (-not $failed) { throw 'Expected duplicate installer names outside culture directories to fail.' }
}
finally { Remove-Item -LiteralPath $root -Recurse -Force }
Write-Output 'Localized installer packaging tests passed.'

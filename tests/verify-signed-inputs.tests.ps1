$ErrorActionPreference = 'Stop'
$root = Join-Path ([System.IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())
$build = Join-Path $root 'build'
$signed = Join-Path $root 'signed'
$staged = Join-Path $signed 'worker\win-x64'
$metadata = Join-Path $root 'metadata'
$verify = Join-Path (Join-Path $PSScriptRoot '..') 'actions\build-wix\verify-signed-inputs.ps1'
function Assert-Throws([scriptblock] $Script, [string] $Pattern) {
	try { & $Script } catch {
		if ($_.Exception.Message -notmatch $Pattern) { throw "Unexpected error '$($_.Exception.Message)'; expected /$Pattern/." }
		return
	}
	throw "Expected failure matching /$Pattern/."
}
try {
	New-Item -ItemType Directory -Path $build, $staged, $metadata -Force | Out-Null
	$file = Join-Path $staged 'worker.exe'
	$other = Join-Path $staged 'other.dll'
	Set-Content -LiteralPath $file -Value 'worker'
	Set-Content -LiteralPath $other -Value 'other'
	@{ sections = @(@{ symbols = @(@{ type = 'File'; fields = @(@{ data = @{ path = $file } }) }) }) } | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath (Join-Path $metadata 'wix-ir.json')
	$zip = Join-Path $build 'test.zip'
	Compress-Archive -Path (Join-Path $metadata 'wix-ir.json') -DestinationPath $zip
	Move-Item -LiteralPath $zip -Destination (Join-Path $build 'test.wixpdb')
	& $verify -BuildDirectory $build -SignedBinaries $signed -RequiredFiles @('worker/win-x64/worker.exe') | Out-Null
	Assert-Throws { & $verify -BuildDirectory $build -SignedBinaries $signed -RequiredFiles @('worker/win-x64/other.dll') } 'did not embed'
	Assert-Throws { & $verify -BuildDirectory $build -SignedBinaries $signed -RequiredFiles @('worker/win-x64/missing.exe') } 'does not exist'
	Assert-Throws { & $verify -BuildDirectory $build -SignedBinaries $signed -RequiredFiles @('../outside.exe') } 'escapes'
	Assert-Throws { & $verify -BuildDirectory $metadata -SignedBinaries $signed -RequiredFiles @('worker/win-x64/worker.exe') } 'Expected one WiX debug database'
}
finally { Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue }
Write-Output 'Signed installer input verification tests passed.'

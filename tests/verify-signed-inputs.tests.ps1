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
	Set-Content -LiteralPath (Join-Path $build 'test.msi') -Value 'msi'
	& $verify -BuildDirectory $build -SignedBinaries $signed -RequiredFiles @('worker/win-x64/worker.exe') | Out-Null
	Assert-Throws { & $verify -BuildDirectory $build -SignedBinaries $signed -RequiredFiles @('worker/win-x64/other.dll') } 'did not embed'
	Assert-Throws { & $verify -BuildDirectory $build -SignedBinaries $signed -RequiredFiles @('worker/win-x64/missing.exe') } 'does not exist'
	Assert-Throws { & $verify -BuildDirectory $build -SignedBinaries $signed -RequiredFiles @('../outside.exe') } 'escapes'
	Assert-Throws { & $verify -BuildDirectory $metadata -SignedBinaries $signed -RequiredFiles @('worker/win-x64/worker.exe') } 'No installers found'

	$localized = Join-Path $build 'fr-FR'
	New-Item -ItemType Directory -Path $localized | Out-Null
	Set-Content -LiteralPath (Join-Path $localized 'test.msi') -Value 'msi'
	Assert-Throws { & $verify -BuildDirectory $build -SignedBinaries $signed -RequiredFiles @('worker/win-x64/worker.exe') } 'Missing WiX debug database'
	Copy-Item -LiteralPath (Join-Path $build 'test.wixpdb') -Destination (Join-Path $localized 'test.wixpdb')
	& $verify -BuildDirectory $build -SignedBinaries $signed -RequiredFiles @('worker/win-x64/worker.exe') | Out-Null
	@{ sections = @(@{ symbols = @(@{ type = 'File'; fields = @(@{ data = @{ path = $other } }) }) }) } | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath (Join-Path $metadata 'wix-ir.json')
	Compress-Archive -Path (Join-Path $metadata 'wix-ir.json') -DestinationPath $zip
	Move-Item -LiteralPath $zip -Destination (Join-Path $localized 'test.wixpdb') -Force
	Assert-Throws { & $verify -BuildDirectory $build -SignedBinaries $signed -RequiredFiles @('worker/win-x64/worker.exe') } 'did not embed'

	$script:database = Join-Path $build 'test.wixpdb'
	function dotnet {
		$target = @($args | Where-Object { $_ -like '-p:OutputPath=*' })[0].Substring(14)
		$filename = if ($args[1] -eq 'bundle.wixproj') { 'test.exe' } else { 'test.msi' }
		$installer = Join-Path $target $filename
		if ($args[0] -eq 'build') {
			Set-Content -LiteralPath $installer -Value 'installer'
			Set-Content -LiteralPath (Join-Path $target 'worker.exe') -Value 'application'
			Copy-Item -LiteralPath $global:testSignedDatabase -Destination (Join-Path $target 'test.wixpdb') -Force
		} else {
			@{ TargetResults = @{ GetTargetPath = @{ Items = @(@{ Identity = $installer }) } } } | ConvertTo-Json -Depth 10
		}
		$global:LASTEXITCODE = 0
	}
	$global:testSignedDatabase = $script:database
	$builder = Join-Path (Join-Path $PSScriptRoot '..') 'actions\build-wix\build-installers.ps1'
	$auto = '[{"name":"setup","project":"setup.wixproj","signed-files":"all"}]'
	$target = Join-Path $root 'output'
	& $builder -Installers $auto -Version '1.0' -BuildDirectory $target -SignedBinaries $signed -SignedPatterns '*.exe' | Out-Null
	if (Test-Path -LiteralPath (Join-Path $target 'setup\worker.exe')) { throw 'Application executable was staged as an installer.' }
	if (-not (Test-Path -LiteralPath (Join-Path $target 'setup\test.msi'))) { throw 'Installer was not staged.' }
	$bundle = '[{"name":"bundle","project":"bundle.wixproj","signed-files":"all"}]'
	& $builder -Installers $bundle -Version '1.0' -BuildDirectory $target -SignedBinaries $signed -SignedPatterns '*.exe' | Out-Null
	if (-not (Test-Path -LiteralPath (Join-Path $target 'bundle\test.exe'))) { throw 'Bundle executable was not staged.' }
	if (Test-Path -LiteralPath (Join-Path $target 'bundle\worker.exe')) { throw 'Application executable was staged as a bundle.' }
	Assert-Throws { & $builder -Installers $auto -Version '1.0' -BuildDirectory $target -SignedBinaries $signed -SignedPatterns "*.exe`n*.dll" } 'did not embed'
	Assert-Throws { & $builder -Installers $auto -Version '1.0' -BuildDirectory $target -SignedBinaries $signed -SignedPatterns '*.msi' } 'No files matching'
	Assert-Throws { & $builder -Installers $auto -Version '1.0' -BuildDirectory $target -SignedBinaries $signed } 'requires signed binaries and signing patterns'
	Assert-Throws { & $builder -Installers $auto -Version '1.0' -BuildDirectory $target -SignedPatterns '*.exe' } 'requires signed binaries and signing patterns'
	& $builder -Installers $auto -Version '1.0' -BuildDirectory $target | Out-Null
	$explicit = '[{"name":"setup","project":"setup.wixproj","signed-files":["worker/win-x64/worker.exe"]}]'
	& $builder -Installers $explicit -Version '1.0' -BuildDirectory $target -SignedBinaries $signed | Out-Null
	Assert-Throws { & $builder -Installers '[{"name":"setup","project":"setup.wixproj","signed-files":["worker/win-x64/other.dll"]}]' -Version '1.0' -BuildDirectory $target -SignedBinaries $signed } 'did not embed'
	Assert-Throws { & $builder -Installers '[{"name":"setup","project":"setup.wixproj","signed-files":"typo"}]' -Version '1.0' -BuildDirectory $target } 'signed-files must be'
	Remove-Item Function:\dotnet
	Remove-Variable -Name testSignedDatabase -Scope Global
}
finally { Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue }
Write-Output 'Signed installer input verification tests passed.'

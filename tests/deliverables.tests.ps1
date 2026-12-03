$ErrorActionPreference = 'Stop'
$actions = Join-Path $PSScriptRoot '..' 'actions'
function Assert-Throws([scriptblock] $Script, [string] $Pattern) {
	try { & $Script } catch {
		if ($_.Exception.Message -notmatch $Pattern) { throw "Unexpected error '$($_.Exception.Message)'; expected /$Pattern/." }
		return
	}
	throw "Expected failure matching /$Pattern/."
}
$root = Join-Path ([System.IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())
New-Item -ItemType Directory -Path $root | Out-Null
try {
	# Signing is opt-in and validates its configuration.
	$sign = Join-Path $actions 'sign-files' 'sign-files.ps1'
	$tree = Join-Path $root 'sign'
	New-Item -ItemType Directory -Path (Join-Path $tree 'sub') -Force | Out-Null
	foreach ($name in 'app.exe', 'sub/tool.EXE', 'sub/My.Lib.dll', 'sub/Third.Party.dll') { Set-Content -LiteralPath (Join-Path $tree $name) -Value 'x' }
	$thumbprint = 'A' * 40
	if (((& $sign -Directory $tree -SubjectName '') -join '') -notmatch 'not configured') { throw 'Signing must be skipped without a thumbprint or subject name.' }
	Assert-Throws { & $sign -Directory $tree -Thumbprint 'abc' } 'thumbprint'
	Assert-Throws { & $sign -Directory $tree -Thumbprint $thumbprint -TimestampUrl 'ftp://x' } 'timestamp'
	$listed = @(& $sign -Directory $tree -Thumbprint $thumbprint -Patterns "*.exe`nMy.*.dll" -ListOnly | ForEach-Object { Split-Path $_ -Leaf })
	if (($listed -join ',') -ne 'app.exe,My.Lib.dll,tool.EXE' -and ($listed -join ',') -ne 'app.exe,tool.EXE,My.Lib.dll') { throw "Unexpected signing targets: $($listed -join ',')" }
	$bySubject = @(& $sign -Directory $tree -ListOnly)
	if ($bySubject.Count -ne 2) { throw 'The default subject name must select signing targets without a thumbprint.' }
	if ($listed -contains 'Third.Party.dll') { throw 'Unmatched third-party dll must not be signed.' }

	# Deliverables are marked with kind and checksums, and verified before release.
	$deliverables = Join-Path $root 'deliverables'
	New-Item -ItemType Directory -Path (Join-Path $deliverables 'binaries'), (Join-Path $deliverables 'installers') -Force | Out-Null
	Set-Content -LiteralPath (Join-Path $deliverables 'binaries' 'app-1.0-win-x64.zip') -Value 'zip'
	Set-Content -LiteralPath (Join-Path $deliverables 'installers' 'app-1.0.msi') -Value 'msi'
	$collect = Join-Path $actions 'collect-deliverables' 'write-manifest.ps1'
	$verify = Join-Path $actions 'verify-deliverables' 'verify-manifest.ps1'
	& $collect -Directory $deliverables -Name 'windows-latest' | Out-Null
	$manifest = @(Get-Content -LiteralPath (Join-Path $deliverables 'deliverables-windows-latest.json') -Raw | ConvertFrom-Json)
	if (($manifest | ForEach-Object { "$($_.kind):$($_.filename)" }) -join ',' -ne 'binary:app-1.0-win-x64.zip,installer:app-1.0.msi') { throw 'Deliverables must be marked by kind.' }
	if (-not (Select-String -LiteralPath (Join-Path $deliverables 'SHA256SUMS-windows-latest.txt') -Pattern 'app-1.0.msi' -Quiet)) { throw 'Checksums file must list deliverables.' }
	& $verify -Directory $deliverables | Out-Null
	Set-Content -LiteralPath (Join-Path $deliverables 'installers' 'extra.msi') -Value 'extra'
	Assert-Throws { & $verify -Directory $deliverables } 'count mismatch'
	Remove-Item -LiteralPath (Join-Path $deliverables 'installers' 'extra.msi')
	Set-Content -LiteralPath (Join-Path $deliverables 'installers' 'app-1.0.msi') -Value 'tampered'
	Assert-Throws { & $verify -Directory $deliverables } 'hash mismatch'
	Set-Content -LiteralPath (Join-Path $deliverables 'stray.txt') -Value 'stray'
	Assert-Throws { & $collect -Directory $deliverables -Name 'other' } 'Unexpected deliverable location'

	# Binary archives are named from application, version and runtime.
	$published = Join-Path $root 'publish'
	foreach ($path in 'Cli/win-x64', 'Service/portable') {
		New-Item -ItemType Directory -Path (Join-Path $published $path) -Force | Out-Null
		Set-Content -LiteralPath (Join-Path $published $path 'file.txt') -Value 'x'
	}
	$archives = Join-Path $root 'archives'
	& (Join-Path $actions 'package-deliverables' 'package-binaries.ps1') -PublishDirectory $published -Version '1.2.3' -OutputDirectory $archives | Out-Null
	if ((Get-ChildItem -LiteralPath $archives | Sort-Object Name | ForEach-Object Name) -join ',' -ne 'Cli-1.2.3-win-x64.zip,Service-1.2.3.zip') { throw 'Unexpected archive names.' }
	Assert-Throws { & (Join-Path $actions 'package-deliverables' 'package-binaries.ps1') -PublishDirectory $published -Version 'bad version' -OutputDirectory $archives } 'Invalid version'

	# Project and installer definitions are validated before building.
	Assert-Throws { & (Join-Path $actions 'publish-binaries' 'publish-projects.ps1') -Projects '[{"name":"../x","project":"a.csproj"}]' -OutputDirectory $root } 'Invalid project name'
	Assert-Throws { & (Join-Path $actions 'publish-binaries' 'publish-projects.ps1') -Projects '[{"name":"a","project":"a.csproj","runtimes":["win x64"]}]' -OutputDirectory $root } 'Invalid runtime'
	Assert-Throws { & (Join-Path $actions 'build-wix' 'build-installers.ps1') -Installers '[{"name":"a","project":"a.wixproj","properties":{"bad name":"1"}}]' -Version '1.0' -BuildDirectory $root } 'Invalid MSBuild property'

	# FTP targets map MSI names to remote directories and are validated before any connection.
	$ftp = Join-Path $actions 'publish-ftp' 'publish-ftp.ps1'
	$msis = Join-Path $root 'msis'
	New-Item -ItemType Directory -Path $msis | Out-Null
	foreach ($name in 'a-1.0.msi', 'b-1.0.msi', 'c-1.0.msi', 'a-1.0.zip') { Set-Content -LiteralPath (Join-Path $msis $name) -Value 'x' }
	$plan = @(& $ftp -Directory $msis -Targets '[{"pattern":"a-*.msi","directory":"/rel/a/"},{"pattern":"b-*.msi","directory":"/rel/b"}]' -ListOnly)
	if ($plan.Count -ne 2 -or ($plan | Where-Object { $_.Name -eq 'a-1.0.msi' }).Directory -ne '/rel/a' -or ($plan | Where-Object { $_.Name -eq 'c-1.0.msi' })) { throw 'FTP plan must map only matched MSIs to their directories.' }
	Assert-Throws { & $ftp -Directory $msis -Targets '[{"pattern":"none-*.msi","directory":"/x"}]' -ListOnly } 'matches no MSI'
	Assert-Throws { & $ftp -Directory $msis -Targets '[{"pattern":"a-*.msi","directory":"/x/../y"}]' -ListOnly } 'Invalid FTP directory'
	Assert-Throws { & $ftp -Directory $msis -Targets '[{"pattern":"a-*.msi","directory":"rel"}]' -ListOnly } 'Invalid FTP directory'
	Assert-Throws { & $ftp -Directory $msis -Targets '[{"pattern":"*.msi","directory":"/x"},{"pattern":"a-*.msi","directory":"/x"}]' -ListOnly } 'Duplicate FTP destination'
	$env:FTP_HOST = ''
	Assert-Throws { & $ftp -Directory $msis -Targets '[{"pattern":"a-*.msi","directory":"/x"}]' } 'FTP_HOST'

	# Docker images get validation or version/latest tags and safe paths.
	$docker = Join-Path $actions 'publish-docker' 'publish-docker.ps1'
	$images = '[{"image":"org/app","dockerfile":"App/Dockerfile","context":"App"},{"image":"org/svc"}]'
	$validate = @(& $docker -Images $images -SourceDirectory $root -ListOnly)
	if ($validate.Count -ne 2 -or ($validate[0].Tags -join ',') -ne 'validation' -or $validate[1].Dockerfile -ne 'Dockerfile' -or $validate[1].Context -ne '.') { throw 'Docker validation plan is wrong.' }
	$release = @(& $docker -Images $images -SourceDirectory $root -Version '1.2.3' -Push -ListOnly)
	if (($release[0].Tags -join ',') -ne '1.2.3') { throw 'Docker push must only tag the version without latest.' }
	$release = @(& $docker -Images $images -SourceDirectory $root -Version '1.2.3' -Latest -Push -ListOnly)
	if (($release[0].Tags -join ',') -ne '1.2.3,latest') { throw 'Docker push must add latest when requested.' }
	$env:GITHUB_REPOSITORY = 'Leosac/My-App'
	$default = @(& $docker -Images '[{}]' -SourceDirectory $root -ListOnly)
	if ($default.Count -ne 1 -or $default[0].Image -ne 'leosac/my-app' -or $default[0].Dockerfile -ne 'Dockerfile' -or $default[0].Context -ne '.') { throw 'Docker defaults must use the lowercased repository and the root Dockerfile.' }
	Assert-Throws { & $docker -Images '[{"image":"Org/App"}]' -SourceDirectory $root -ListOnly } 'Invalid Docker image name'
	Assert-Throws { & $docker -Images '[{"image":"org/a","context":"../x"}]' -SourceDirectory $root -ListOnly } 'Invalid path'
	Assert-Throws { & $docker -Images '[{"image":"org/a","dockerfile":"/etc/Dockerfile"}]' -SourceDirectory $root -ListOnly } 'Invalid path'
	Assert-Throws { & $docker -Images '[{"image":"org/a"},{"image":"org/a"}]' -SourceDirectory $root -ListOnly } 'Duplicate Docker image'
	Assert-Throws { & $docker -Images '[{"image":"org/a"}]' -SourceDirectory $root -Push -ListOnly } 'Invalid image version'
}
finally { Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue }
Write-Output 'Deliverable tests passed.'

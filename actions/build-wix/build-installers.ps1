param(
	[Parameter(Mandatory = $true)]
	[string] $Installers,
	[Parameter(Mandatory = $true)]
	[string] $Version,
	[Parameter(Mandatory = $true)]
	[string] $BuildDirectory,
	[string] $SignedBinaries = '',
	[string] $SignedPatterns = ''
)

$ErrorActionPreference = 'Stop'
$entries = @(ConvertFrom-Json -InputObject $Installers | ForEach-Object { $_ })
$names = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
foreach ($entry in $entries) {
	if ($entry.name -notmatch '^[A-Za-z0-9_.-]+$') { throw "Invalid installer name '$($entry.name)'. Use letters, digits, '.', '_' or '-'." }
	if (-not $entry.project) { throw "Project path is required for installer '$($entry.name)'." }
	if (-not $names.Add($entry.name)) { throw "Duplicate installer name: $($entry.name)" }
	$signedFiles = $entry.'signed-files'
	$automatic = $signedFiles -is [string] -and $signedFiles -ceq 'all'
	if ($entry.PSObject.Properties['signed-files'] -and -not $automatic) {
		if ($signedFiles -isnot [array] -or $signedFiles.Count -eq 0 -or @($signedFiles | Where-Object { $_ -isnot [string] -or [string]::IsNullOrWhiteSpace($_) }).Count -gt 0) {
			throw "Installer '$($entry.name)' signed-files must be 'all' or a nonempty array of paths."
		}
	}
	$target = Join-Path $BuildDirectory $entry.name
	$properties = @('-p:Configuration=Release')
	if ($SignedBinaries) { $properties += "-p:SignedBinariesPath=$([System.IO.Path]::GetFullPath($SignedBinaries))" }
	if ($entry.properties) {
		foreach ($property in $entry.properties.PSObject.Properties) {
			if ($property.Name -notmatch '^[A-Za-z_][A-Za-z0-9_]*$') { throw "Invalid MSBuild property name '$($property.Name)' for installer '$($entry.name)'." }
			$properties += "-p:$($property.Name)=$(([string] $property.Value).Replace('{version}', $Version))"
		}
	}
	$temp = Join-Path ([System.IO.Path]::GetTempPath()) ("wix-build-" + [guid]::NewGuid().ToString('N'))
	if (Test-Path -LiteralPath $temp) { throw "Temporary build directory already exists: '$temp'." }
	New-Item -ItemType Directory -Path $temp | Out-Null
	try {
		$properties += "-p:OutputPath=$temp"
		dotnet build $entry.project @properties
		if ($LASTEXITCODE -ne 0) { throw "WiX build failed for $($entry.name) with exit code $LASTEXITCODE." }
		$result = dotnet msbuild $entry.project @properties '-getTargetResult:GetTargetPath' '-verbosity:quiet'
		if ($LASTEXITCODE -ne 0) { throw "Could not determine WiX outputs for $($entry.name); exit code $LASTEXITCODE." }
		$paths = @(($result | ConvertFrom-Json).TargetResults.GetTargetPath.Items | ForEach-Object { $_.Identity })
		if ($paths.Count -eq 0) { throw "WiX build for $($entry.name) produced no installer target paths." }
		$prefix = [System.IO.Path]::GetFullPath($temp).TrimEnd([System.IO.Path]::DirectorySeparatorChar, [System.IO.Path]::AltDirectorySeparatorChar) + [System.IO.Path]::DirectorySeparatorChar
		foreach ($path in $paths) {
			$fullPath = [System.IO.Path]::GetFullPath($path)
			if (-not $fullPath.StartsWith($prefix, [System.StringComparison]::OrdinalIgnoreCase) -or [System.IO.Path]::GetExtension($fullPath) -notin '.msi', '.exe') { throw "Invalid installer output path '$fullPath'." }
			if (-not (Test-Path -LiteralPath $fullPath -PathType Leaf)) { throw "WiX installer output is missing: '$fullPath'." }
			$destination = Join-Path $target $fullPath.Substring($prefix.Length)
			New-Item -ItemType Directory -Path (Split-Path $destination -Parent) -Force | Out-Null
			Copy-Item -LiteralPath $fullPath -Destination $destination
			$database = [System.IO.Path]::ChangeExtension($fullPath, '.wixpdb')
			if (Test-Path -LiteralPath $database -PathType Leaf) { Copy-Item -LiteralPath $database -Destination ([System.IO.Path]::ChangeExtension($destination, '.wixpdb')) }
		}
	}
	finally { Remove-Item -LiteralPath $temp -Recurse -Force }
	if ($automatic -and ($SignedBinaries -or $SignedPatterns)) {
		if (-not $SignedBinaries -or -not $SignedPatterns) { throw "Installer '$($entry.name)' requires signed binaries and signing patterns for automatic verification." }
		$root = [System.IO.Path]::GetFullPath($SignedBinaries).TrimEnd([System.IO.Path]::DirectorySeparatorChar, [System.IO.Path]::AltDirectorySeparatorChar)
		$selector = Join-Path (Join-Path (Split-Path $PSScriptRoot -Parent) 'sign-files') 'sign-files.ps1'
		$required = @(& $selector -Directory $root -Patterns $SignedPatterns | ForEach-Object { $_.Substring($root.Length + 1) })
		& (Join-Path $PSScriptRoot 'verify-signed-inputs.ps1') -BuildDirectory $target -SignedBinaries $root -RequiredFiles $required
	}
	elseif ($SignedBinaries -and $signedFiles) {
		& (Join-Path $PSScriptRoot 'verify-signed-inputs.ps1') -BuildDirectory $target -SignedBinaries $SignedBinaries -RequiredFiles @($entry.'signed-files')
	}
}
Write-Output "Built $($entries.Count) installer project(s)."

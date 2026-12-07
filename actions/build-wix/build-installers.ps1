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
	$arguments = @('build', $entry.project, '--configuration', 'Release', '--output', $target)
	if ($SignedBinaries) { $arguments += "-p:SignedBinariesPath=$([System.IO.Path]::GetFullPath($SignedBinaries))" }
	if ($entry.properties) {
		foreach ($property in $entry.properties.PSObject.Properties) {
			if ($property.Name -notmatch '^[A-Za-z_][A-Za-z0-9_]*$') { throw "Invalid MSBuild property name '$($property.Name)' for installer '$($entry.name)'." }
			$arguments += "-p:$($property.Name)=$(([string] $property.Value).Replace('{version}', $Version))"
		}
	}
	dotnet @arguments
	if ($LASTEXITCODE -ne 0) { throw "WiX build failed for $($entry.name) with exit code $LASTEXITCODE." }
	$outputs = @(Get-ChildItem -LiteralPath $target -File -Recurse | Where-Object { $_.Extension -in '.msi', '.exe' })
	if ($outputs.Count -eq 0) { throw "WiX build for $($entry.name) produced no .msi or .exe." }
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

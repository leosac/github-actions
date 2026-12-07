param(
	[Parameter(Mandatory = $true)]
	[string] $Installers,
	[Parameter(Mandatory = $true)]
	[string] $Version,
	[Parameter(Mandatory = $true)]
	[string] $BuildDirectory,
	[string] $SignedBinaries = ''
)

$ErrorActionPreference = 'Stop'
$entries = @(ConvertFrom-Json -InputObject $Installers)
$names = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
foreach ($entry in $entries) {
	if ($entry.name -notmatch '^[A-Za-z0-9_.-]+$') { throw "Invalid installer name '$($entry.name)'. Use letters, digits, '.', '_' or '-'." }
	if (-not $entry.project) { throw "Project path is required for installer '$($entry.name)'." }
	if (-not $names.Add($entry.name)) { throw "Duplicate installer name: $($entry.name)" }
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
	if ($SignedBinaries -and $entry.'signed-files') {
		& (Join-Path $PSScriptRoot 'verify-signed-inputs.ps1') -BuildDirectory $target -SignedBinaries $SignedBinaries -RequiredFiles @($entry.'signed-files')
	}
}
Write-Output "Built $($entries.Count) installer project(s)."

param(
	[Parameter(Mandatory = $true)]
	[string] $Projects,
	[Parameter(Mandatory = $true)]
	[string] $OutputDirectory,
	[string] $Version = ''
)

$ErrorActionPreference = 'Stop'
if ($Version -and $Version -notmatch '^[0-9A-Za-z][0-9A-Za-z.+-]*$') { throw "Invalid publish version '$Version'." }
$entries = @(ConvertFrom-Json -InputObject $Projects)
$names = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
foreach ($entry in $entries) {
	if ($entry.name -notmatch '^[A-Za-z0-9_.-]+$') { throw "Invalid project name '$($entry.name)'. Use letters, digits, '.', '_' or '-'." }
	if (-not $entry.project) { throw "Project path is required for '$($entry.name)'." }
	if (-not $names.Add($entry.name)) { throw "Duplicate project name: $($entry.name)" }
	$runtimes = @($entry.runtimes | Where-Object { $_ })
	if ($runtimes.Count -eq 0) { $runtimes = @('portable') }
	foreach ($runtime in $runtimes) {
		if ($runtime -notmatch '^[A-Za-z0-9.-]+$') { throw "Invalid runtime identifier '$runtime' for '$($entry.name)'." }
		$target = Join-Path (Join-Path $OutputDirectory $entry.name) $runtime
		$arguments = @('publish', $entry.project, '--configuration', 'Release', '--output', $target)
		if ($runtime -ne 'portable') {
			$arguments += @('--runtime', $runtime, '--self-contained', ($(if ($entry.'self-contained') { 'true' } else { 'false' })))
		}
		if ($entry.'single-file') { $arguments += '-p:PublishSingleFile=true' }
		if ($Version) { $arguments += "-p:Version=$Version" }
		dotnet @arguments
		if ($LASTEXITCODE -ne 0) { throw "dotnet publish failed for $($entry.name) ($runtime) with exit code $LASTEXITCODE." }
	}
}
Write-Output "Published $($entries.Count) project(s)."

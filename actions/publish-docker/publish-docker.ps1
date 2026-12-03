param(
	[Parameter(Mandatory = $true)]
	[string] $Images,
	[Parameter(Mandatory = $true)]
	[string] $SourceDirectory,
	[string] $Version = '',
	[switch] $Latest,
	[switch] $Push,
	[switch] $ListOnly
)

$ErrorActionPreference = 'Stop'
$entries = @(ConvertFrom-Json -InputObject $Images)
if ($entries.Count -eq 0) { throw 'No Docker images configured.' }
if ($Push -and $Version -notmatch '^[A-Za-z0-9_][A-Za-z0-9_.-]{0,127}$') { throw "Invalid image version '$Version'." }
$namePattern = '^[a-z0-9]+(?:[._-][a-z0-9]+)*(?:/[a-z0-9]+(?:[._-][a-z0-9]+)*)*$'
$plan = [System.Collections.Generic.List[object]]::new()
$seen = [System.Collections.Generic.HashSet[string]]::new()
foreach ($entry in $entries) {
	if (-not $entry.image) { $entry | Add-Member -NotePropertyName image -NotePropertyValue $(if ($env:GITHUB_REPOSITORY) { $env:GITHUB_REPOSITORY.ToLowerInvariant() } else { throw 'An image name is required outside GitHub Actions.' }) -Force }
	if ($entry.image -cnotmatch $namePattern) { throw "Invalid Docker image name '$($entry.image)'. Use a lowercase repository such as myorg/myimage." }
	if (-not $seen.Add($entry.image)) { throw "Duplicate Docker image: $($entry.image)" }
	$dockerfile = if ($entry.dockerfile) { [string] $entry.dockerfile } else { 'Dockerfile' }
	$context = if ($entry.context) { [string] $entry.context } else { '.' }
	foreach ($path in $dockerfile, $context) {
		if ([System.IO.Path]::IsPathRooted($path) -or $path -match '(^|[\\/])\.\.([\\/]|$)') { throw "Invalid path '$path' for image '$($entry.image)'. Use a path relative to the repository without '..'." }
	}
	$tags = if ($Push) { @($Version) + $(if ($Latest) { 'latest' }) } else { @('validation') }
	$plan.Add([pscustomobject]@{ Image = $entry.image; Dockerfile = $dockerfile; Context = $context; Tags = @($tags) })
}
if ($ListOnly) { return $plan }

foreach ($item in $plan) {
	$arguments = @('build', '--file', (Join-Path $SourceDirectory $item.Dockerfile))
	foreach ($tag in $item.Tags) { $arguments += @('--tag', "$($item.Image):$tag") }
	$arguments += (Join-Path $SourceDirectory $item.Context)
	docker @arguments
	if ($LASTEXITCODE -ne 0) { throw "Docker build failed for $($item.Image) with exit code $LASTEXITCODE." }
}
if (-not $Push) { Write-Output "Validated $($plan.Count) Docker image build(s)."; return }

foreach ($name in 'DOCKERHUB_USERNAME', 'DOCKERHUB_TOKEN') {
	if (-not [Environment]::GetEnvironmentVariable($name)) { throw "Environment variable $name is required to push Docker images." }
}
$env:DOCKERHUB_TOKEN | docker login --username $env:DOCKERHUB_USERNAME --password-stdin
if ($LASTEXITCODE -ne 0) { throw 'Docker Hub login failed.' }
try {
	foreach ($item in $plan) {
		foreach ($tag in $item.Tags) {
			docker push "$($item.Image):$tag"
			if ($LASTEXITCODE -ne 0) { throw "Docker push failed for $($item.Image):$tag." }
		}
	}
}
finally { docker logout | Out-Null }
Write-Output "Pushed $($plan.Count) Docker image(s)."

param(
	[Parameter(Mandatory = $true)]
	[string] $Directory
)

$ErrorActionPreference = 'Stop'
if (-not (Test-Path -LiteralPath $Directory)) {
	Write-Output 'No deliverables to verify.'
	return
}
$root = (Resolve-Path -LiteralPath $Directory).Path
$manifests = @(Get-ChildItem -LiteralPath $root -Filter 'deliverables-*.json' -File -Recurse)
$expected = [System.Collections.Generic.Dictionary[string, string]]::new([System.StringComparer]::OrdinalIgnoreCase)
foreach ($manifest in $manifests) {
	foreach ($entry in @(Get-Content -LiteralPath $manifest.FullName -Raw | ConvertFrom-Json)) {
		if ($entry.path -notmatch '^(binaries|installers)/[^/]+$') { throw "Invalid deliverable path: $($entry.path)" }
		if ($expected.ContainsKey($entry.path)) { throw "Duplicate deliverable: $($entry.path)" }
		$expected[$entry.path] = $entry.sha256
	}
}
$actual = @(Get-ChildItem -LiteralPath $root -File -Recurse | Where-Object { $_.Name -notlike 'deliverables-*.json' -and $_.Name -notlike 'SHA256SUMS-*.txt' })
if ($actual.Count -ne $expected.Count) { throw 'Deliverable manifest count mismatch.' }
foreach ($file in $actual) {
	$relative = [System.IO.Path]::GetRelativePath($root, $file.FullName).Replace('\', '/')
	if (-not $expected.ContainsKey($relative)) { throw "Deliverable is not listed in the manifest: $relative" }
	if ((Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash.ToLowerInvariant() -ne $expected[$relative]) { throw "Deliverable hash mismatch: $relative" }
}
Write-Output "Verified $($actual.Count) deliverable(s)."

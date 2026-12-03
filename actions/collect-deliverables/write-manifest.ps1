param(
	[Parameter(Mandatory = $true)]
	[string] $Directory,
	[Parameter(Mandatory = $true)]
	[string] $Name
)

$ErrorActionPreference = 'Stop'
if ($Name -notmatch '^[A-Za-z0-9_.-]+$') { throw "Invalid manifest name '$Name'." }
$root = (Resolve-Path -LiteralPath $Directory).Path
$kinds = @{ binaries = 'binary'; installers = 'installer' }
$entries = [System.Collections.Generic.List[object]]::new()
$filenames = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
foreach ($file in @(Get-ChildItem -LiteralPath $root -File -Recurse | Sort-Object FullName)) {
	if ($file.Name -like 'deliverables-*.json' -or $file.Name -like 'SHA256SUMS-*.txt') { continue }
	$relative = [System.IO.Path]::GetRelativePath($root, $file.FullName).Replace('\', '/')
	$folder = $relative.Split('/')[0]
	if ($relative -eq $file.Name -or -not $kinds.ContainsKey($folder)) { throw "Unexpected deliverable location: $relative. Use binaries/ or installers/." }
	if ($file.Length -eq 0) { throw "Empty deliverable: $relative" }
	if (-not $filenames.Add($file.Name)) { throw "Duplicate deliverable file name: $($file.Name)" }
	$entries.Add([pscustomobject]@{
		filename = $file.Name
		path = $relative
		kind = $kinds[$folder]
		size = $file.Length
		sha256 = (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
	})
}
if ($entries.Count -eq 0) { throw "No deliverables found in $Directory." }
ConvertTo-Json -InputObject @($entries.ToArray()) -Depth 4 | Set-Content -LiteralPath (Join-Path $root "deliverables-$Name.json") -Encoding utf8
($entries | ForEach-Object { "$($_.sha256)  $($_.filename)" }) | Set-Content -LiteralPath (Join-Path $root "SHA256SUMS-$Name.txt") -Encoding utf8
Write-Output "Recorded $($entries.Count) deliverable(s)."

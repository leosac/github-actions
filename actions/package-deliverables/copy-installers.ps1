param(
	[Parameter(Mandatory = $true)]
	[string] $BuildDirectory,
	[Parameter(Mandatory = $true)]
	[string] $OutputDirectory
)

$ErrorActionPreference = 'Stop'
New-Item -ItemType Directory -Path $OutputDirectory -Force | Out-Null
$count = 0
foreach ($file in @(Get-ChildItem -LiteralPath $BuildDirectory -File -Recurse | Where-Object { $_.Extension -in '.msi', '.exe' })) {
	$destination = Join-Path $OutputDirectory $file.Name
	if (Test-Path -LiteralPath $destination) { throw "Duplicate installer file name: $($file.Name)" }
	Copy-Item -LiteralPath $file.FullName -Destination $destination
	$count++
}
if ($count -eq 0) { throw "No installers found in $BuildDirectory." }
Write-Output "Collected $count installer file(s)."

param(
	[Parameter(Mandatory = $true)]
	[string] $BuildDirectory,
	[Parameter(Mandatory = $true)]
	[string] $OutputDirectory
)

$ErrorActionPreference = 'Stop'
$files = @(Get-ChildItem -LiteralPath $BuildDirectory -File -Recurse | Where-Object { $_.Extension -in '.msi', '.exe' })
if ($files.Count -eq 0) { throw "No installers found in $BuildDirectory." }
$duplicates = @($files | Group-Object Name | Where-Object { $_.Count -gt 1 } | ForEach-Object { $_.Name })
$names = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
$copies = foreach ($file in $files) {
	$name = $file.Name
	if ($duplicates -contains $name) {
		$culture = $file.Directory.Name
		if ($culture -notmatch '^[a-zA-Z]{2,3}-[a-zA-Z]{2}$') { throw "Duplicate installer file name without a culture directory: $name" }
		$name = "$($file.BaseName)-$culture$($file.Extension)"
	}
	if (-not $names.Add($name)) { throw "Duplicate installer file name: $name" }
	[pscustomobject]@{ Source = $file.FullName; Destination = (Join-Path $OutputDirectory $name) }
}
New-Item -ItemType Directory -Path $OutputDirectory -Force | Out-Null
foreach ($copy in $copies) {
	if (Test-Path -LiteralPath $copy.Destination) { throw "Duplicate installer file name: $($copy.Destination)" }
	Copy-Item -LiteralPath $copy.Source -Destination $copy.Destination
}
Write-Output "Collected $($files.Count) installer file(s)."

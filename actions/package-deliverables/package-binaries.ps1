param(
	[Parameter(Mandatory = $true)]
	[string] $PublishDirectory,
	[Parameter(Mandatory = $true)]
	[string] $Version,
	[Parameter(Mandatory = $true)]
	[string] $OutputDirectory
)

$ErrorActionPreference = 'Stop'
if ($Version -notmatch '^[0-9A-Za-z][0-9A-Za-z.+-]*$') { throw "Invalid version '$Version'." }
New-Item -ItemType Directory -Path $OutputDirectory -Force | Out-Null
$count = 0
foreach ($application in @(Get-ChildItem -LiteralPath $PublishDirectory -Directory)) {
	foreach ($runtime in @(Get-ChildItem -LiteralPath $application.FullName -Directory)) {
		$suffix = if ($runtime.Name -eq 'portable') { '' } else { "-$($runtime.Name)" }
		$archive = Join-Path $OutputDirectory "$($application.Name)-$Version$suffix.zip"
		if (Test-Path -LiteralPath $archive) { throw "Duplicate deliverable: $archive" }
		Compress-Archive -Path (Join-Path $runtime.FullName '*') -DestinationPath $archive
		$count++
	}
}
if ($count -eq 0) { throw "No published output found in $PublishDirectory." }
Write-Output "Packaged $count binary archive(s)."

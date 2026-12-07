param(
	[Parameter(Mandatory = $true)]
	[string] $Directory,
	[string] $Patterns = '*.exe'
)

$ErrorActionPreference = 'Stop'
$wildcards = @($Patterns -split '[\r\n]+' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
if ($wildcards.Count -eq 0) { throw 'At least one signing pattern is required.' }
$targets = @(Get-ChildItem -LiteralPath $Directory -File -Recurse | Where-Object {
	$name = $_.Name
	@($wildcards | Where-Object { $name -like $_ }).Count -gt 0
} | Sort-Object FullName)
if ($targets.Count -eq 0) { throw "No files matching the signing patterns were found in $Directory." }
if (@($targets | Where-Object { $_.FullName -match '[,\r\n]' }).Count -gt 0) { throw 'Signing paths cannot contain commas or newlines.' }
$targets | ForEach-Object { $_.FullName }

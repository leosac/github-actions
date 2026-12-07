param(
	[Parameter(Mandatory = $true)]
	[string] $BuildDirectory,
	[Parameter(Mandatory = $true)]
	[string] $SignedBinaries,
	[Parameter(Mandatory = $true)]
	[string[]] $RequiredFiles
)

$ErrorActionPreference = 'Stop'
$root = [System.IO.Path]::GetFullPath($SignedBinaries).TrimEnd([System.IO.Path]::DirectorySeparatorChar, [System.IO.Path]::AltDirectorySeparatorChar) + [System.IO.Path]::DirectorySeparatorChar
$databases = @(Get-ChildItem -LiteralPath $BuildDirectory -Filter '*.wixpdb' -File -Recurse)
if ($databases.Count -ne 1) { throw "Expected one WiX debug database in '$BuildDirectory' to verify signed installer inputs; found $($databases.Count)." }
Add-Type -AssemblyName System.IO.Compression.FileSystem
$archive = [System.IO.Compression.ZipFile]::OpenRead($databases[0].FullName)
try {
	$entry = $archive.GetEntry('wix-ir.json')
	if (-not $entry) { throw 'WiX debug database does not contain wix-ir.json.' }
	$reader = [System.IO.StreamReader]::new($entry.Open())
	try { $metadata = $reader.ReadToEnd() | ConvertFrom-Json }
	finally { $reader.Dispose() }
}
finally { $archive.Dispose() }
$paths = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
foreach ($section in $metadata.sections) {
	foreach ($symbol in $section.symbols) {
		if ($symbol.type -ne 'File') { continue }
		foreach ($field in $symbol.fields) {
			if ($field.data.path) { [void] $paths.Add([System.IO.Path]::GetFullPath([string] $field.data.path)) }
		}
	}
}
foreach ($relative in $RequiredFiles) {
	if ([string]::IsNullOrWhiteSpace($relative) -or [System.IO.Path]::IsPathRooted($relative)) { throw "Invalid signed installer input '$relative'." }
	$expected = [System.IO.Path]::GetFullPath((Join-Path $root $relative))
	if (-not $expected.StartsWith($root, [System.StringComparison]::OrdinalIgnoreCase)) { throw "Signed installer input escapes the signed binaries directory: '$relative'." }
	if (-not (Test-Path -LiteralPath $expected -PathType Leaf)) { throw "Required signed installer input does not exist: '$expected'." }
	if (-not $paths.Contains($expected)) { throw "Installer did not embed required signed input '$expected'." }
}
Write-Output "Verified $($RequiredFiles.Count) signed installer input(s)."

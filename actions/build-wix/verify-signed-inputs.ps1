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
$installers = @(Get-ChildItem -LiteralPath $BuildDirectory -File -Recurse | Where-Object { $_.Extension -in '.msi', '.exe' })
if ($installers.Count -eq 0) { throw "No installers found in '$BuildDirectory' to verify signed inputs." }
$expectedPaths = foreach ($relative in $RequiredFiles) {
	if ([string]::IsNullOrWhiteSpace($relative) -or [System.IO.Path]::IsPathRooted($relative)) { throw "Invalid signed installer input '$relative'." }
	$expected = [System.IO.Path]::GetFullPath((Join-Path $root $relative))
	if (-not $expected.StartsWith($root, [System.StringComparison]::OrdinalIgnoreCase)) { throw "Signed installer input escapes the signed binaries directory: '$relative'." }
	if (-not (Test-Path -LiteralPath $expected -PathType Leaf)) { throw "Required signed installer input does not exist: '$expected'." }
	$expected
}
Add-Type -AssemblyName System.IO.Compression.FileSystem
foreach ($installer in $installers) {
	$database = [System.IO.Path]::ChangeExtension($installer.FullName, '.wixpdb')
	if (-not (Test-Path -LiteralPath $database -PathType Leaf)) { throw "Missing WiX debug database for installer '$($installer.FullName)': '$database'." }
	$archive = [System.IO.Compression.ZipFile]::OpenRead($database)
	try {
		$entry = $archive.GetEntry('wix-ir.json')
		if (-not $entry) { throw "WiX debug database '$database' does not contain wix-ir.json." }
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
	foreach ($expected in $expectedPaths) {
		if (-not $paths.Contains($expected)) { throw "Installer '$($installer.FullName)' did not embed required signed input '$expected'." }
	}
}
Write-Output "Verified $($RequiredFiles.Count) signed installer input(s) in $($installers.Count) installer(s)."

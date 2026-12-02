param(
	[Parameter(Mandatory = $true)]
	[string] $PackagesDirectory,
	[Parameter(Mandatory = $true)]
	[string] $Repository,
	[Parameter(Mandatory = $true)]
	[string] $ReportDirectory
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.IO.Compression.FileSystem
$packages = @(Get-ChildItem -LiteralPath $PackagesDirectory -Filter '*.nupkg' -File -Recurse)
if ($packages.Count -eq 0) {
	throw 'No original NuGet packages found. This promotion workflow supports NuGet packages only.'
}
New-Item -ItemType Directory -Path $ReportDirectory -Force | Out-Null
$manifest = [System.Collections.Generic.List[object]]::new()
$names = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
$identities = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
foreach ($package in $packages) {
	if (-not $names.Add($package.Name)) { throw "Duplicate package filename: $($package.Name)" }
	$archive = [System.IO.Compression.ZipFile]::OpenRead($package.FullName)
	try {
		$specifications = @($archive.Entries | Where-Object { $_.FullName -match '^[^/\\]+\.nuspec$' })
		if ($specifications.Count -ne 1) { throw "Expected exactly one root nuspec in $($package.Name)" }
		$reader = [System.IO.StreamReader]::new($specifications[0].Open())
		try {
			$settings = [System.Xml.XmlReaderSettings]::new()
			$settings.DtdProcessing = [System.Xml.DtdProcessing]::Prohibit
			$settings.XmlResolver = $null
			$xmlReader = [System.Xml.XmlReader]::Create($reader, $settings)
			try {
				$specification = [System.Xml.XmlDocument]::new()
				$specification.XmlResolver = $null
				$specification.Load($xmlReader)
			}
			finally { $xmlReader.Dispose() }
		}
		finally { $reader.Dispose() }
		$metadata = $specification.SelectSingleNode('/*[local-name()="package"]/*[local-name()="metadata"]')
		$id = $metadata.SelectSingleNode('*[local-name()="id"]').InnerText
		$version = $metadata.SelectSingleNode('*[local-name()="version"]').InnerText
		$repositoryNode = $metadata.SelectSingleNode('*[local-name()="repository"]')
		if ($id -notmatch '^[A-Za-z0-9_.-]+$' -or $version -notmatch '^[0-9][0-9A-Za-z.+-]*$') { throw 'Invalid package identity.' }
		if ($package.Name -ine "$id.$version.nupkg") { throw "Package filename does not match nuspec: $($package.Name)" }
		if (-not $identities.Add("$id/$version")) { throw "Duplicate package identity: $id/$version" }
		if ($null -eq $repositoryNode -or ($repositoryNode.GetAttribute('url').TrimEnd('/') -ireplace '\.git$', '') -ine "https://github.com/$Repository") {
			throw "Package repository does not match $Repository : $($package.Name)"
		}
		$manifest.Add([pscustomobject]@{
			filename = $package.Name
			id = $id
			version = $version
			sha256 = (Get-FileHash -LiteralPath $package.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
		})
	}
	finally { $archive.Dispose() }
}
ConvertTo-Json -InputObject @($manifest.ToArray()) -Depth 4 | Set-Content -LiteralPath (Join-Path $ReportDirectory 'packages.json') -Encoding utf8
Write-Output "Validated $($manifest.Count) original package(s); SHA256 manifest generated."

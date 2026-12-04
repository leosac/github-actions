param(
	[Parameter(Mandatory = $true)]
	[string] $Directory,
	[Parameter(Mandatory = $true)]
	[string] $Targets,
	[string] $MetadataDirectory = '',
	[switch] $ListOnly
)

$ErrorActionPreference = 'Stop'
$entries = ConvertFrom-Json -InputObject $Targets
$plan = [System.Collections.Generic.List[object]]::new()
$planned = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
$files = @(Get-ChildItem -LiteralPath $Directory -File -Recurse | Where-Object { $_.Extension -eq '.msi' })
foreach ($entry in $entries) {
	if (-not $entry.pattern -or $entry.pattern -match '[\\/]') { throw "Invalid FTP target pattern '$($entry.pattern)'. Use a file name wildcard such as product-*.msi." }
	if ($entry.directory -notmatch '^/[A-Za-z0-9_./ -]*$' -or $entry.directory -match '(^|/)\.\.(/|$)') { throw "Invalid FTP directory '$($entry.directory)'. Use an absolute path without '..'." }
	$matched = @($files | Where-Object { $_.Name -like $entry.pattern })
	if ($matched.Count -eq 0) { throw "FTP target '$($entry.pattern)' matches no MSI." }
	foreach ($file in $matched) {
		if ($file.Name -match '[\r\n]') { throw 'FTP installer filenames must not contain line breaks.' }
		if (-not $planned.Add("$($entry.directory)/$($file.Name)")) { throw "Duplicate FTP destination for $($file.Name)." }
		$plan.Add([pscustomobject]@{ File = $file.FullName; Name = $file.Name; Directory = $entry.directory.TrimEnd('/') })
	}
}
if ($plan.Count -eq 0) { throw 'No MSI selected for FTP publication.' }
if ($MetadataDirectory) {
	if (-not (Test-Path -LiteralPath $MetadataDirectory -PathType Container)) { throw "Release metadata directory does not exist: $MetadataDirectory" }
	$directories = @($plan | ForEach-Object { $_.Directory } | Select-Object -Unique)
	foreach ($name in 'CHANGELOG.md', 'CHANGELOG_FR.md', 'latestversion') {
		$path = Join-Path $MetadataDirectory $name
		if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { continue }
		$file = Get-Item -LiteralPath $path
		foreach ($destination in $directories) {
			$plan.Add([pscustomobject]@{ File = $file.FullName; Name = $name; Directory = $destination })
		}
	}
}
if ($ListOnly) { return $plan }

foreach ($name in 'FTP_HOST', 'FTP_USERNAME', 'FTP_PASSWORD') {
	if (-not [Environment]::GetEnvironmentVariable($name)) { throw "Environment variable $name is required for FTP publication." }
}
$ftpHost = $env:FTP_HOST
if ([Uri]::CheckHostName($ftpHost) -eq [UriHostNameType]::Unknown) { throw 'FTP_HOST must be a hostname or IP address, without a scheme or path.' }
$port = 21
if ($env:FTP_PORT -and (-not [int]::TryParse($env:FTP_PORT, [ref] $port) -or $port -lt 1 -or $port -gt 65535)) { throw 'FTP_PORT must be between 1 and 65535.' }
if ($env:FTP_USERNAME.Contains(':')) { throw 'FTP_USERNAME must not contain a colon.' }
$tls = $env:FTP_ALLOW_PLAIN -ne 'true'
$curlName = if ($env:OS -eq 'Windows_NT') { 'curl.exe' } else { 'curl' }
$curl = (Get-Command $curlName -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source

function ConvertTo-CurlConfigValue([string] $Value) {
	return $Value.Replace('\', '\\').Replace('"', '\"').Replace("`r", '\r').Replace("`n", '\n').Replace("`t", '\t')
}

$credentials = ConvertTo-CurlConfigValue "$($env:FTP_USERNAME):$($env:FTP_PASSWORD)"
$configuration = "user = `"$credentials`""
$address = if ($ftpHost.Contains(':')) { "[$ftpHost]" } else { $ftpHost }
foreach ($item in $plan) {
	$final = "$($item.Directory)/$($item.Name)"
	$encodedPath = (($final.TrimStart('/') + '.part').Split('/') | ForEach-Object { [Uri]::EscapeDataString($_) }) -join '/'
	$arguments = @(
		'--disable', '--config', '-', '--silent', '--show-error', '--fail',
		'--proto', '=ftp', '--connect-timeout', '30', '--max-time', '1800',
		'--ftp-pasv', '--ftp-create-dirs',
		'--upload-file', $item.File,
		'--url', "ftp://${address}:$port/%2f$encodedPath",
		'--quote', "-RNFR $final.part", '--quote', "-RNTO $final"
	)
	if ($tls) { $arguments += '--ssl-reqd' }
	$configuration | & $curl @arguments
	if ($LASTEXITCODE -ne 0) { throw "FTP upload or rename failed for $($item.Name) with curl exit code $LASTEXITCODE. The final installer was not confirmed published." }
	Write-Output "Uploaded $($item.Name) to $final"
}

param(
	[Parameter(Mandatory = $true)]
	[string] $Directory,
	[Parameter(Mandatory = $true)]
	[string] $Targets,
	[switch] $ListOnly
)

$ErrorActionPreference = 'Stop'
$entries = @(ConvertFrom-Json -InputObject $Targets)
$plan = [System.Collections.Generic.List[object]]::new()
$planned = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
$files = @(Get-ChildItem -LiteralPath $Directory -File -Recurse | Where-Object { $_.Extension -eq '.msi' })
foreach ($entry in $entries) {
	if (-not $entry.pattern -or $entry.pattern -match '[\\/]') { throw "Invalid FTP target pattern '$($entry.pattern)'. Use a file name wildcard such as product-*.msi." }
	if ($entry.directory -notmatch '^/[A-Za-z0-9_./ -]*$' -or $entry.directory -match '(^|/)\.\.(/|$)') { throw "Invalid FTP directory '$($entry.directory)'. Use an absolute path without '..'." }
	$matched = @($files | Where-Object { $_.Name -like $entry.pattern })
	if ($matched.Count -eq 0) { throw "FTP target '$($entry.pattern)' matches no MSI." }
	foreach ($file in $matched) {
		if (-not $planned.Add("$($entry.directory)/$($file.Name)")) { throw "Duplicate FTP destination for $($file.Name)." }
		$plan.Add([pscustomobject]@{ File = $file.FullName; Name = $file.Name; Directory = $entry.directory.TrimEnd('/') })
	}
}
if ($plan.Count -eq 0) { throw 'No MSI selected for FTP publication.' }
if ($ListOnly) { return $plan }

foreach ($name in 'FTP_HOST', 'FTP_USERNAME', 'FTP_PASSWORD') {
	if (-not [Environment]::GetEnvironmentVariable($name)) { throw "Environment variable $name is required for FTP publication." }
}
$ftpHost = $env:FTP_HOST
$port = if ($env:FTP_PORT) { [int] $env:FTP_PORT } else { 21 }
$tls = $env:FTP_ALLOW_PLAIN -ne 'true'
$credential = [System.Net.NetworkCredential]::new($env:FTP_USERNAME, $env:FTP_PASSWORD)

function Invoke-Ftp([string] $Path, [string] $Method, [string] $RenameTo = '', [string] $LocalFile = '') {
	$request = [System.Net.FtpWebRequest]::Create("ftp://${ftpHost}:$port$Path")
	$request.Method = $Method
	$request.Credentials = $credential
	$request.EnableSsl = $tls
	$request.UseBinary = $true
	$request.UsePassive = $true
	if ($RenameTo) { $request.RenameTo = $RenameTo }
	if ($LocalFile) {
		$source = [System.IO.File]::OpenRead($LocalFile)
		try { $target = $request.GetRequestStream(); try { $source.CopyTo($target) } finally { $target.Dispose() } } finally { $source.Dispose() }
	}
	$response = $request.GetResponse()
	$response.Dispose()
}

foreach ($item in $plan) {
	$current = ''
	foreach ($segment in @($item.Directory.Split('/') | Where-Object { $_ })) {
		$current += "/$segment"
		try { Invoke-Ftp $current ([System.Net.WebRequestMethods+Ftp]::MakeDirectory) } catch { Write-Verbose "Directory $current not created: $($_.Exception.Message)" }
	}
	$final = "$($item.Directory)/$($item.Name)"
	Invoke-Ftp "$final.part" ([System.Net.WebRequestMethods+Ftp]::UploadFile) -LocalFile $item.File
	try { Invoke-Ftp $final ([System.Net.WebRequestMethods+Ftp]::DeleteFile) } catch { Write-Verbose "No previous $final." }
	Invoke-Ftp "$final.part" ([System.Net.WebRequestMethods+Ftp]::Rename) -RenameTo $item.Name
	Write-Output "Uploaded $($item.Name) to $final"
}

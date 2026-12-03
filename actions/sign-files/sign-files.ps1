param(
	[Parameter(Mandatory = $true)]
	[string] $Directory,
	[string] $Patterns = '*.exe',
	[string] $Thumbprint = '',
	[string] $SubjectName = 'Leosac',
	[string] $TimestampUrl = 'http://time.certum.pl',
	[string] $PrepareCommand = '',
	[string] $SigntoolPath = '',
	[switch] $ListOnly
)

$ErrorActionPreference = 'Stop'
if (-not $Thumbprint -and -not $SubjectName) {
	Write-Output 'Code signing is not configured; skipping.'
	return
}
if ($Thumbprint -and $Thumbprint -notmatch '^[0-9A-Fa-f]{40}$') { throw 'signing-thumbprint must be the 40-character SHA-1 thumbprint of the certificate.' }
# The thumbprint takes priority over the subject name.
$certificate = if ($Thumbprint) { @('/sha1', $Thumbprint) } else { @('/n', $SubjectName) }
if ($TimestampUrl -notmatch '^https?://') { throw 'signing-timestamp-url must be an http(s) URL.' }
$wildcards = @($Patterns -split '[\r\n]+' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
if ($wildcards.Count -eq 0) { throw 'At least one signing pattern is required when signing is configured.' }
$targets = @(Get-ChildItem -LiteralPath $Directory -File -Recurse | Where-Object {
	$name = $_.Name
	@($wildcards | Where-Object { $name -like $_ }).Count -gt 0
} | Sort-Object FullName)
if ($ListOnly) {
	$targets | ForEach-Object { $_.FullName }
	return
}
if (-not [System.Runtime.InteropServices.RuntimeInformation]::IsOSPlatform([System.Runtime.InteropServices.OSPlatform]::Windows)) {
	throw 'Code signing requires a Windows runner with the certificate available (for example Certum SimplySign or a token).'
}
if ($targets.Count -eq 0) {
	Write-Output "No files matching the signing patterns were found in $Directory."
	return
}
if ($PrepareCommand) {
	& pwsh -NoProfile -NonInteractive -Command $PrepareCommand
	if ($LASTEXITCODE -ne 0) { throw "signing-prepare-command failed (exit $LASTEXITCODE)." }
}
if (-not $SigntoolPath) {
	$command = Get-Command signtool.exe -ErrorAction SilentlyContinue
	if ($command) { $SigntoolPath = $command.Source }
	else {
		$kits = Join-Path ${env:ProgramFiles(x86)} 'Windows Kits\10\bin'
		$found = Get-ChildItem -LiteralPath $kits -Filter signtool.exe -Recurse -ErrorAction SilentlyContinue | Where-Object { $_.FullName -match '\\x64\\' } | Sort-Object FullName -Descending | Select-Object -First 1
		if (-not $found) { throw 'signtool.exe was not found on the runner. Install the Windows SDK.' }
		$SigntoolPath = $found.FullName
	}
}
foreach ($target in $targets) {
	& $SigntoolPath sign @certificate /fd sha256 /t $TimestampUrl $target.FullName
	if ($LASTEXITCODE -ne 0) { throw "Signing failed for $($target.Name) (exit $LASTEXITCODE)." }
	& $SigntoolPath verify /pa $target.FullName
	if ($LASTEXITCODE -ne 0) { throw "Signature verification failed for $($target.Name) (exit $LASTEXITCODE)." }
}
Write-Output "Signed $($targets.Count) file(s)."

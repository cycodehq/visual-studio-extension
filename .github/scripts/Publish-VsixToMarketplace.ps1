# Publishes a VSIX to the Visual Studio Marketplace with VsixPublisher.exe.
#
# Skips the upload when the Marketplace already has this version, so a re-tag after a partially
# successful release only publishes what is missing.
#
# Tolerates VsixPublisher's known telemetry crash: VsixPublisher starts a Visual Studio telemetry
# session on every run, and Microsoft ships VsixPublisher.exe.config with binding redirects that
# don't match its bundled DLLs (System.Memory, ...). The process then throws an unhandled
# System.IO.FileLoadException and exits with 0xE0434352 (-532462766) after the command succeeded.
#   https://github.com/microsoft/VSExtensibility/issues/300
#   https://developercommunity.visualstudio.com/t/VsixPublisher-crashes-with-SystemIOFil/10552685
# The crash is tolerated only when VsixPublisher also printed the command's success code
# (VsixPub0041 for login, VsixPub0038 for publish). Same approach as
# https://github.com/jessehouwing/vs-marketplace/pull/139, extended to publish.

param(
    [string] $VsixPublisher,
    [string] $PersonalAccessToken,
    [Parameter(Mandatory = $true)] [string] $Payload,
    [Parameter(Mandatory = $true)] [string] $PublishManifest,
    # Only report whether the version would be uploaded or skipped. Needs no VsixPublisher or token.
    [switch] $DryRun
)

$ErrorActionPreference = 'Stop'

$Manifest = Get-Content $PublishManifest -Raw | ConvertFrom-Json
$ExtensionId = "$($Manifest.publisher).$($Manifest.identity.internalName)"

Add-Type -AssemblyName System.IO.Compression.FileSystem
$Zip = [System.IO.Compression.ZipFile]::OpenRead((Resolve-Path $Payload).Path)
try {
    $Reader = New-Object System.IO.StreamReader($Zip.GetEntry('extension.vsixmanifest').Open())
    [xml] $VsixManifest = $Reader.ReadToEnd()
    $Reader.Dispose()
} finally {
    $Zip.Dispose()
}
$Version = $VsixManifest.PackageManifest.Metadata.Identity.Version

$Query = @{ filters = @(@{ criteria = @(@{ filterType = 7; value = $ExtensionId }) }); flags = 1 } | ConvertTo-Json -Depth 5
$Result = Invoke-RestMethod -Method Post -Uri 'https://marketplace.visualstudio.com/_apis/public/gallery/extensionquery' `
    -Headers @{ Accept = 'application/json;api-version=3.0-preview.1' } -ContentType 'application/json' -Body $Query
$Published = @($Result.results[0].extensions | ForEach-Object { $_.versions.version })
if ($Published -contains $Version) {
    Write-Output "$ExtensionId $Version is already on the Marketplace, skipping upload."
    exit 0
}
if ($DryRun) {
    Write-Output "$ExtensionId $Version is not on the Marketplace yet, a release would upload it."
    exit 0
}
if (-not $VsixPublisher -or -not $PersonalAccessToken) { throw 'VsixPublisher and PersonalAccessToken are required unless -DryRun is set' }

function Invoke-VsixPublisher([string] $SuccessCode, [string[]] $Arguments) {
    $ErrorActionPreference = 'Continue'
    & $VsixPublisher @Arguments 2>&1 | ForEach-Object { "$_" } | Tee-Object -Variable Lines | Out-Host
    $ExitCode = $LASTEXITCODE
    if ($ExitCode -eq 0) { return }

    $Output = $Lines -join "`n"
    $Succeeded = $Output -match "\b$SuccessCode\b"
    $TelemetryCrash = ($Output -match 'System\.IO\.FileLoadException') -and ($Output -match 'Microsoft\.VisualStudio\.Telemetry')
    if ($Succeeded -and $TelemetryCrash) {
        Write-Output "::warning::VsixPublisher $($Arguments[0]) succeeded ($SuccessCode) but then crashed in telemetry (exit code $ExitCode). Continuing; see microsoft/VSExtensibility#300."
        return
    }
    throw "VsixPublisher $($Arguments[0]) failed with exit code $ExitCode"
}

Invoke-VsixPublisher 'VsixPub0041' @('login', '-personalAccessToken', $PersonalAccessToken, '-publisherName', $Manifest.publisher)
Invoke-VsixPublisher 'VsixPub0038' @('publish', '-payload', $Payload, '-publishManifest', $PublishManifest)
exit 0

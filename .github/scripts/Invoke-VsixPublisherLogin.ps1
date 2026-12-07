# Runs `VsixPublisher.exe login`, tolerating its known telemetry-teardown crash.
#
# VsixPublisher starts a Visual Studio telemetry session on every run. When that session shuts down at
# process exit it can throw an unhandled System.IO.FileLoadException (System.Memory, ...), because
# Microsoft ships VsixPublisher.exe.config with binding redirects that don't match its bundled DLLs.
# The process then exits with 0xE0434352 (-532462766) even though login already succeeded.
#   https://github.com/microsoft/VSExtensibility/issues/300
#   https://developercommunity.visualstudio.com/t/VsixPublisher-crashes-with-SystemIOFil/10552685
#
# The crash is tolerated only when VsixPublisher printed its login success message first.
# `publish` is not wrapped: it has no equivalent success message, so a crash there must still fail the job.
# Same approach as https://github.com/jessehouwing/vs-marketplace/pull/139

param(
    [Parameter(Mandatory = $true)] [string] $VsixPublisher,
    [Parameter(Mandatory = $true)] [string] $PersonalAccessToken,
    [Parameter(Mandatory = $true)] [string] $PublisherName
)

$ErrorActionPreference = 'Continue'

& $VsixPublisher login -personalAccessToken $PersonalAccessToken -publisherName $PublisherName 2>&1 |
    ForEach-Object { "$_" } |
    Tee-Object -Variable Lines
$ExitCode = $LASTEXITCODE
$Output = $Lines -join "`n"

if ($ExitCode -eq 0) { exit 0 }  # `exit` also resets the caller's $LASTEXITCODE

$LoggedIn = $Output -match "Publisher '$([regex]::Escape($PublisherName))' is now logged-in"
$TelemetryCrash = ($Output -match 'System\.IO\.FileLoadException') -and ($Output -match 'Microsoft\.VisualStudio\.Telemetry')

if ($LoggedIn -and $TelemetryCrash) {
    Write-Output "::warning::VsixPublisher crashed in telemetry teardown after a successful login (exit code $ExitCode). Continuing; see microsoft/VSExtensibility#300."
    exit 0
}

throw "VsixPublisher login failed with exit code $ExitCode"

<#
.SYNOPSIS
  Wrap a signed .msix/.appx into a double-clickable setup.exe (single file, self-contained).

.DESCRIPTION
  build-setup-exe.ps1 -MsixPath <path> [-OutputPath <path>] [-Force]

  The generated setup.exe embeds the MSIX as a resource, extracts it to a temp
  folder at runtime, and installs it with Add-AppxPackage (elevated). It is a
  self-contained single-file .NET executable, so the target machine does not
  need the .NET runtime installed.

  NOTE ON WiX: WiX Burn (wix build) was evaluated. Burn's Chain supports only
  Bundle/Exe/Msi/Msp/Msu packages - there is no MSIX package type. Installing
  an MSIX therefore still requires a custom helper EXE that calls Add-AppxPackage
  (or a custom BootstrapperApplication). WiX v7 additionally requires accepting
  the OSMF EULA. This script implements that helper directly as the equivalent
  single-file bootstrapper, with no WiX/MSI/BAL runtime dependency.

.SIGNING / TRUST NOTES (important)
  * The MSIX must be signed. A self-signed/test certificate is NOT trusted by
    Windows by default. Add-AppxPackage will fail with 0x800B0109 unless you:
      - import the certificate into LocalMachine\TrustedPeople (admin), e.g.
          certutil -addstore -f TrustedPeople <your-cert>.cer
        or
      - enable Developer Mode (Settings -> Privacy & security -> For developers).
  * setup.exe requests administrator elevation via its application manifest.
    A UAC prompt will appear on double-click; this is expected.
  * The bundle is NOT code-signed by this script. Sign setup.exe with signtool
    if you distribute it outside a trusted environment.
  * Target requires Windows 10/11 with App Installer; WinUI 3 apps may also
    need the Windows App SDK runtime if the MSIX does not include it.

.EXAMPLE
  .\build-setup-exe.ps1 -MsixPath .\artifacts\Bili.Copilot.msix
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$MsixPath,

    [string]$OutputPath,

    [switch]$Force
)

$ErrorActionPreference = 'Stop'

function Get-RepoRoot { return $PSScriptRoot }

function Resolve-InputPath {
    param([string]$Path, [string]$Base)
    if ([System.IO.Path]::IsPathRooted($Path)) {
        return [System.IO.Path]::GetFullPath($Path)
    }
    return [System.IO.Path]::GetFullPath((Join-Path $Base $Path))
}

$repoRoot = Get-RepoRoot
if (-not $repoRoot) { $repoRoot = (Get-Location).Path }

$msixFull = Resolve-InputPath -Path $MsixPath -Base (Get-Location).Path
if (-not (Test-Path -LiteralPath $msixFull -PathType Leaf)) {
    throw "MSIX not found: $msixFull"
}
$ext = [System.IO.Path]::GetExtension($msixFull).ToLowerInvariant()
if ($ext -ne '.msix' -and $ext -ne '.appx' -and $ext -ne '.msixbundle') {
    throw "Expected a .msix, .appx or .msixbundle file, got: $ext"
}

if (-not $OutputPath) {
    $OutputPath = Join-Path $repoRoot 'setup.exe'
}
$outputFull = Resolve-InputPath -Path $OutputPath -Base (Get-Location).Path
if ((Test-Path -LiteralPath $outputFull) -and (-not $Force)) {
    throw "Output already exists: $outputFull  (use -Force to overwrite)"
}

# Build outside the repository so the repo's global.json (SDK 10.0.100) cannot
# force SDK resolution. This script only needs the installed SDK (8.0+).
$buildRoot = Join-Path $env:TEMP ('bili-setup-build-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $buildRoot -Force | Out-Null

$csproj = @'
<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup>
    <OutputType>WinExe</OutputType>
    <TargetFramework>net8.0-windows</TargetFramework>
    <UseWindowsForms>true</UseWindowsForms>
    <AssemblyName>setup</AssemblyName>
    <RootNamespace>BiliCopilot.Setup</RootNamespace>
    <ApplicationManifest>app.manifest</ApplicationManifest>
    <Nullable>disable</Nullable>
    <ImplicitUsings>disable</ImplicitUsings>
    <SelfContained>true</SelfContained>
    <RuntimeIdentifier>win-x64</RuntimeIdentifier>
    <PublishSingleFile>true</PublishSingleFile>
    <EnableCompressionInSingleFile>true</EnableCompressionInSingleFile>
    <IncludeNativeLibrariesForSelfExtract>true</IncludeNativeLibrariesForSelfExtract>
    <DebugType>none</DebugType>
  </PropertyGroup>
  <ItemGroup>
    <EmbeddedResource Include="Payload.msix" LogicalName="BiliCopilot.Setup.Payload.msix" />
  </ItemGroup>
</Project>
'@

$manifest = @'
<?xml version="1.0" encoding="utf-8"?>
<assembly manifestVersion="1.0" xmlns="urn:schemas-microsoft-com:asm.v1">
  <assemblyIdentity version="1.0.0.0" name="BiliCopilot.Setup" />
  <trustInfo xmlns="urn:schemas-microsoft-com:asm.v3">
    <security>
      <requestedPrivileges>
        <requestedExecutionLevel level="requireAdministrator" uiAccess="false" />
      </requestedPrivileges>
    </security>
  </trustInfo>
  <compatibility xmlns="urn:schemas-microsoft-com:compatibility.v1">
    <application>
      <supportedOS Id="{8e0f7a12-bfb3-4fe8-b9a5-48fd50a15a9a}" />
    </application>
  </compatibility>
</assembly>
'@

$program = @'
using System;
using System.Diagnostics;
using System.IO;
using System.Reflection;
using System.Windows.Forms;

namespace BiliCopilot.Setup
{
    internal static class Program
    {
        private const string ResourceName = "BiliCopilot.Setup.Payload.msix";
        private const string SuccessMarker = "APPX_INSTALL_OK";

        [STAThread]
        private static int Main(string[] args)
        {
            Application.EnableVisualStyles();
            Application.SetCompatibleTextRenderingDefault(false);

            string tempDir = Path.Combine(
                Path.GetTempPath(),
                "BiliCopilotSetup_" + Guid.NewGuid().ToString("N"));

            try
            {
                Directory.CreateDirectory(tempDir);
                string msixPath = Path.Combine(tempDir, "Bili.Copilot.msix");

                using (Stream stream = Assembly.GetExecutingAssembly().GetManifestResourceStream(ResourceName))
                {
                    if (stream == null)
                        throw new InvalidOperationException("Embedded MSIX payload is missing.");
                    using (FileStream file = File.Create(msixPath))
                        stream.CopyTo(file);
                }

                string escaped = msixPath.Replace("'", "''");
                string psCommand =
                    "$ErrorActionPreference = 'Stop'; " +
                    "Add-AppxPackage -Path '" + escaped + "' -ForceUpdateIfNewer; " +
                    "Write-Output '" + SuccessMarker + "'";

                string system32 = Environment.GetFolderPath(Environment.SpecialFolder.System);
                var psi = new ProcessStartInfo
                {
                    FileName = Path.Combine(system32, "WindowsPowerShell\\v1.0\\powershell.exe"),
                    Arguments = "-NoProfile -NonInteractive -ExecutionPolicy Bypass -Command \"" + psCommand + "\"",
                    UseShellExecute = false,
                    RedirectStandardOutput = true,
                    RedirectStandardError = true,
                    CreateNoWindow = true
                };

                using (Process proc = Process.Start(psi))
                {
                    string stdout = proc.StandardOutput.ReadToEnd();
                    string stderr = proc.StandardError.ReadToEnd();
                    proc.WaitForExit();

                    if (proc.ExitCode == 0 && stdout.Contains(SuccessMarker))
                    {
                        MessageBox.Show(
                            "Bili.Copilot installed successfully.",
                            "Bili.Copilot Setup",
                            MessageBoxButtons.OK,
                            MessageBoxIcon.Information);
                        return 0;
                    }

                    string detail = (stderr + "\n" + stdout).Trim();
                    if (detail.Length > 1200) detail = detail.Substring(0, 1200) + "\n...";
                    MessageBox.Show(
                        "Installation failed.\n\n" + detail +
                        "\n\nEnsure the MSIX is signed and its certificate is trusted " +
                        "(LocalMachine\\TrustedPeople or Developer Mode).",
                        "Bili.Copilot Setup - Error",
                        MessageBoxButtons.OK,
                        MessageBoxIcon.Error);
                    return 1;
                }
            }
            catch (Exception ex)
            {
                MessageBox.Show(
                    "Setup error:\n\n" + ex.Message,
                    "Bili.Copilot Setup - Error",
                    MessageBoxButtons.OK,
                    MessageBoxIcon.Error);
                return 1;
            }
            finally
            {
                try
                {
                    if (Directory.Exists(tempDir)) Directory.Delete(tempDir, true);
                }
                catch { /* best effort cleanup */ }
            }
        }
    }
}
'@

try {
    [System.IO.File]::WriteAllText((Join-Path $buildRoot 'setup.csproj'), $csproj, (New-Object System.Text.UTF8Encoding($false)))
    [System.IO.File]::WriteAllText((Join-Path $buildRoot 'app.manifest'), $manifest, (New-Object System.Text.UTF8Encoding($false)))
    [System.IO.File]::WriteAllText((Join-Path $buildRoot 'Program.cs'), $program, (New-Object System.Text.UTF8Encoding($false)))
    Copy-Item -LiteralPath $msixFull -Destination (Join-Path $buildRoot 'Payload.msix') -Force

    $publishDir = Join-Path $buildRoot 'publish'
    Write-Host "Publishing self-contained setup.exe (win-x64) ..."
    & dotnet publish (Join-Path $buildRoot 'setup.csproj') `
        -c Release `
        -r win-x64 `
        --self-contained true `
        -p:PublishSingleFile=true `
        -p:EnableCompressionInSingleFile=true `
        -o $publishDir
    if ($LASTEXITCODE -ne 0) { throw "dotnet publish failed with exit code $LASTEXITCODE" }

    $builtExe = Join-Path $publishDir 'setup.exe'
    if (-not (Test-Path -LiteralPath $builtExe -PathType Leaf)) { throw "setup.exe was not produced by dotnet publish" }

    $outDir = [System.IO.Path]::GetDirectoryName($outputFull)
    if (-not (Test-Path -LiteralPath $outDir)) { New-Item -ItemType Directory -Path $outDir -Force | Out-Null }
    Copy-Item -LiteralPath $builtExe -Destination $outputFull -Force

    Write-Host ""
    Write-Host "OK: setup.exe written to $outputFull"
    Write-Host "    Source MSIX: $msixFull"
    Write-Host ""
    Write-Host "Signing / trust reminders:"
    Write-Host "  - Trust the MSIX signing certificate (certutil -addstore -f TrustedPeople <cert>.cer)"
    Write-Host "    or enable Developer Mode, otherwise Add-AppxPackage fails with 0x800B0109."
    Write-Host "  - setup.exe requests administrator (UAC prompt on double-click)."
    Write-Host "  - Sign setup.exe with signtool before wide distribution."
}
finally {
    if (Test-Path -LiteralPath $buildRoot) {
        Remove-Item -LiteralPath $buildRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}

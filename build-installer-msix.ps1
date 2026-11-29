<#
.SYNOPSIS
    构建标准 MSIX (Sideload) 安装包，不触碰 Portable 通道。
.DESCRIPTION
    默认构建 AOT 原生版本。构建前会设置进程级 LIB（SDK/MSVC 库路径），
    绕过沙箱拦截 reg.exe 导致 vcvarsall 找不到 Windows SDK 的问题。
    如需回退非 AOT 版本，加 -NoAot 开关。
    签名证书 CN=Richasy 与 Package.appxmanifest 的 Publisher 一致；过期时自动重建。
#>
[CmdletBinding()]
param(
    [string]$Configuration = 'Release',
    [ValidateSet('x64', 'x86', 'ARM64')]
    [string]$Platform = 'x64',
    [switch]$NoAot,
    [string]$DotnetPath = 'C:\Users\Janlhin\.dotnet10\dotnet.exe'
)

$ErrorActionPreference = 'Stop'

$RepoRoot     = Split-Path -Parent $MyInvocation.MyCommand.Path
$Project      = Join-Path $RepoRoot 'src\Desktop\BiliCopilot.UI\BiliCopilot.UI.csproj'
$SolutionDir  = Join-Path $RepoRoot 'src\'
$AppxDir      = Join-Path $RepoRoot 'AppPackages-AOT\'
$CertName     = 'BiliCopilot.UI_SideloadKey.pfx'
$CertPath     = Join-Path $RepoRoot "src\Desktop\BiliCopilot.UI\$CertName"
$Rid          = 'win-' + $Platform.ToLowerInvariant()

# --- 1. 确保签名证书（CN=Richasy，匹配 manifest Publisher） ---
$cert = $null
if (Test-Path $CertPath) {
    try {
        $candidate = [System.Security.Cryptography.X509Certificates.X509Certificate2]::new($CertPath)
        if ($candidate.Subject -eq 'CN=Richasy' -and $candidate.NotAfter -gt (Get-Date).AddDays(30)) {
            $cert = $candidate
        }
    } catch {
        Write-Warning "现有证书无法读取，将重新生成：$($_.Exception.Message)"
    }
}
if (-not $cert) {
    Write-Host '生成新的 CN=Richasy 自签名证书（有效期 5 年）...'
    $cert = New-SelfSignedCertificate -Type Custom -Subject 'CN=Richasy' `
        -KeyUsage DigitalSignature -FriendlyName 'BiliCopilot Sideload' `
        -CertStoreLocation 'Cert:\CurrentUser\My' `
        -TextExtension @('2.5.29.37={text}1.3.6.1.5.5.7.3.3') `
        -NotAfter (Get-Date).AddYears(5)
    $bytes = $cert.Export([System.Security.Cryptography.X509Certificates.X509ContentType]::Pfx)
    [System.IO.File]::WriteAllBytes($CertPath, $bytes)
}
Write-Host ("签名证书: {0}  指纹: {1}  有效期至: {2}" -f $cert.Subject, $cert.Thumbprint, $cert.NotAfter)

# --- 2. 清理残留 MSBuild 节点，避免 obj 文件锁冲突 ---
& $DotnetPath build-server shutdown | Out-Null

# --- 3. AOT 构建所需 LIB（沙箱拦截 reg.exe，vcvarsall 无法发现 SDK） ---
if (-not $NoAot) {
    $libPaths = @(
        'C:\Program Files\Microsoft Visual Studio\2022\Community\VC\Tools\MSVC\14.44.35207\lib\x64',
        'C:\Program Files (x86)\Windows Kits\10\Lib\10.0.26100.0\um\x64',
        'C:\Program Files (x86)\Windows Kits\10\Lib\10.0.26100.0\ucrt\x64'
    )
    foreach ($p in $libPaths) {
        if (-not (Test-Path $p)) { throw "AOT 所需 LIB 路径不存在：$p" }
    }
    $env:LIB = $libPaths -join ';'
    Write-Host "已设置进程级 LIB（AOT 原生代码生成所需）"
} else {
    Write-Host '非 AOT 回退模式（-NoAot），跳过 LIB 设置'
}

# --- 4. 构建标准 MSIX（Sideload + 签名） ---
$buildArgs = @(
    'publish', $Project,
    '-c', $Configuration,
    '-r', $Rid,
    "-p:Platform=$Platform",
    "-p:PublishProfile=win-$($Platform.ToLowerInvariant())",
    "-p:SolutionDir=$SolutionDir",
    '-p:UapAppxPackageBuildMode=SideloadOnly',
    '-p:AppxBundle=Never',
    '-p:GenerateAppxPackageOnBuild=true',
    '-p:AppxPackageSigningEnabled=true',
    "-p:PackageCertificateKeyFile=$CertName",
    "-p:AppxPackageDir=$AppxDir"
)
if ($NoAot) {
    $buildArgs += '-p:PublishAot=false'
}

Write-Host ("构建命令: {0} {1}" -f $DotnetPath, ($buildArgs -join ' '))
& $DotnetPath @buildArgs
$exitCode = $LASTEXITCODE
Write-Host "EXITCODE=$exitCode"
if ($exitCode -ne 0) {
    throw "MSIX 构建失败，EXIT=$exitCode"
}

# --- 5. 定位产物并验证签名 ---
$msix = Get-ChildItem -Path $AppxDir -Filter '*.msix' -Recurse -File |
    Where-Object { $_.FullName -notmatch '\\Dependencies\\' } |
    Sort-Object LastWriteTime -Descending |
    Select-Object -First 1
if (-not $msix) {
    throw '未找到 MSIX 产物'
}
$sig = Get-AuthenticodeSignature -FilePath $msix.FullName
Write-Host ('产物: {0}' -f $msix.FullName)
Write-Host ('大小: {0:N1} MB' -f ($msix.Length / 1MB))
if ($sig.SignerCertificate) {
    Write-Host ('签名: Status={0}; Signer={1}; Thumbprint={2}' -f $sig.Status, $sig.SignerCertificate.Subject, $sig.SignerCertificate.Thumbprint)
} else {
    Write-Warning "未检测到签名者: $($sig.StatusMessage)"
}
Write-Host '提示: 自签名证书需将同目录 .cer 导入 TrustedPeople 后才能安装。'
exit 0

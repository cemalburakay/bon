[CmdletBinding()]
param(
    [switch]$SkipPathRegistration,
    [switch]$SkipUpdate,
    [switch]$SkipModel
)
# Running this script again is always safe: every step first checks what is already in place and only
# changes what differs from tools\tool-lock.json. It updates the clone, then the tools, then the model.

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$env:PYTHONDONTWRITEBYTECODE = '1'
$env:PYTHONUTF8 = '1'
$env:PYTHONUNBUFFERED = '1'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$RepoRoot = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..')).Path
$ToolsRoot = Join-Path $RepoRoot 'tools'
$ToolLockPath = Join-Path $ToolsRoot 'tool-lock.json'
try {
    $ToolLock = Get-Content -LiteralPath $ToolLockPath -Raw -Encoding UTF8 | ConvertFrom-Json
} catch {
    [Console]::Error.WriteLine("[ERROR] Could not read tool lock: $ToolLockPath ($($_.Exception.Message))")
    exit 1
}
$DownloadRoot = Join-Path $ToolsRoot $ToolLock.layout.download_dir
$PythonRoot = Join-Path $ToolsRoot $ToolLock.layout.python_dir
$PythonExe = Join-Path $PythonRoot 'python.exe'
$VenvRoot = Join-Path $RepoRoot '.venv'
$VenvPythonExe = Join-Path $VenvRoot 'Scripts\python.exe'
$PrismRoot = Join-Path $ToolsRoot $ToolLock.layout.runtime_dir
$PrismServer = Join-Path $PrismRoot $ToolLock.runtime.server_executable
$MsvcRoot = Join-Path $ToolsRoot $ToolLock.layout.msvc_dir
$WixRoot = Join-Path $ToolsRoot $ToolLock.layout.wix_dir
$PythonVersion = $ToolLock.python.version
$PythonArchiveName = $ToolLock.python.embedded_archive
$PythonArchiveUrl = "https://www.python.org/ftp/python/$PythonVersion/$PythonArchiveName"
$PythonArchiveSha256 = $ToolLock.python.sha256
$PipVersion = $ToolLock.pip.version
$PipArchiveName = $ToolLock.pip.archive_name
$PipWheelName = $ToolLock.pip.wheel
$PipArchiveSha256 = $ToolLock.pip.sha256
$PrismRelease = $ToolLock.runtime.release
$PrismReleaseUrl = "https://github.com/$($ToolLock.runtime.repository)/releases/download/$PrismRelease"

function Get-Sha256 {
    param([Parameter(Mandatory = $true)][string]$Path)
    $Stream = [IO.File]::OpenRead($Path)
    $Algorithm = [Security.Cryptography.SHA256]::Create()
    try {
        $HashBytes = $Algorithm.ComputeHash($Stream)
        return ([BitConverter]::ToString($HashBytes)).Replace('-', '').ToUpperInvariant()
    } finally {
        $Algorithm.Dispose()
        $Stream.Dispose()
    }
}

function Expand-ZipArchive {
    # Dependency-free replacement for Expand-Archive: overwrites existing files and rejects path traversal.
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][string]$DestinationPath
    )
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $DestinationFull = [IO.Path]::GetFullPath($DestinationPath).TrimEnd('\') + '\'
    [IO.Directory]::CreateDirectory($DestinationFull) | Out-Null
    $Zip = [IO.Compression.ZipFile]::OpenRead((Resolve-Path -LiteralPath $Path).Path)
    try {
        foreach ($Entry in $Zip.Entries) {
            $Target = [IO.Path]::GetFullPath((Join-Path $DestinationFull $Entry.FullName))
            if (-not $Target.StartsWith($DestinationFull, [StringComparison]::OrdinalIgnoreCase)) {
                throw "Archive entry escapes the destination: $($Entry.FullName)"
            }
            if ($Entry.FullName.EndsWith('/') -or $Entry.FullName.EndsWith('\')) {
                [IO.Directory]::CreateDirectory($Target) | Out-Null
                continue
            }
            [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($Target)) | Out-Null
            [IO.Compression.ZipFileExtensions]::ExtractToFile($Entry, $Target, $true)
        }
    } finally {
        $Zip.Dispose()
    }
}

function Invoke-Native {
    # Run a native program without letting its stderr output stop the script; returns its text output.
    param([Parameter(Mandatory = $true)][string]$FilePath, [string[]]$Arguments = @())
    $Previous = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try { $Output = (& $FilePath @Arguments 2>&1 | Out-String).Trim() } finally { $ErrorActionPreference = $Previous }
    return $Output
}

function Update-Repository {
    # Fast-forward the clone to its upstream branch. Never discards local work: any doubt means "skip".
    # Returns $true when new commits were pulled, so the caller can restart with the updated script.
    if ($SkipUpdate) { return $false }
    $Git = Get-Command git.exe -ErrorAction SilentlyContinue
    if (-not $Git -or -not (Test-Path -LiteralPath (Join-Path $RepoRoot '.git'))) {
        Write-Host 'Update: not a git clone (or git is not installed); using the files as they are.'
        return $false
    }
    $env:GIT_TERMINAL_PROMPT = '0'
    $env:GCM_INTERACTIVE = 'never'
    $Before = Invoke-Native $Git.Source @('-C', $RepoRoot, 'rev-parse', 'HEAD')
    if ($LASTEXITCODE -ne 0) { Write-Host 'Update: skipped (the clone has no commits).'; return $false }
    $null = Invoke-Native $Git.Source @('-C', $RepoRoot, 'rev-parse', '--abbrev-ref', '--symbolic-full-name', '@{u}')
    if ($LASTEXITCODE -ne 0) { Write-Host 'Update: skipped (the current branch has no upstream branch).'; return $false }
    $Dirty = Invoke-Native $Git.Source @('-C', $RepoRoot, 'status', '--porcelain', '--untracked-files=no')
    if ($LASTEXITCODE -ne 0 -or $Dirty) {
        Write-Warning 'Update skipped: the clone has local changes. Commit or revert them and rerun setup to update.'
        return $false
    }
    $null = Invoke-Native $Git.Source @('-C', $RepoRoot, 'fetch', '--quiet')
    if ($LASTEXITCODE -ne 0) { Write-Warning 'Update skipped: could not reach the remote repository.'; return $false }
    $null = Invoke-Native $Git.Source @('-C', $RepoRoot, 'merge', '--ff-only', '--quiet', '@{u}')
    if ($LASTEXITCODE -ne 0) {
        Write-Warning 'Update skipped: the local branch has diverged from its upstream and cannot be fast-forwarded.'
        return $false
    }
    $After = Invoke-Native $Git.Source @('-C', $RepoRoot, 'rev-parse', 'HEAD')
    if ($After -ne $Before) {
        Write-Host "Update: pulled new commits ($($Before.Substring(0, 7)) -> $($After.Substring(0, 7)))."
        return $true
    }
    Write-Host 'Update: the clone is already up to date.'
    return $false
}

function Set-FileText {
    # Write a small generated file only when its content differs, so a rerun leaves it untouched.
    param([Parameter(Mandatory = $true)][string]$Path, [Parameter(Mandatory = $true)][string]$Text, [Text.Encoding]$Encoding = [Text.Encoding]::ASCII)
    if ((Test-Path -LiteralPath $Path -PathType Leaf) -and [IO.File]::ReadAllText($Path, $Encoding) -ceq $Text) { return }
    [IO.File]::WriteAllText($Path, $Text, $Encoding)
}

function Test-InstallMarker {
    # A marker is written only after a component was extracted completely, so an interrupted or
    # outdated extraction is detected and repeated.
    param([Parameter(Mandatory = $true)][string]$Directory, [Parameter(Mandatory = $true)][string]$Expected)
    $Marker = Join-Path $Directory '.bon-installed'
    if (-not (Test-Path -LiteralPath $Marker -PathType Leaf)) { return $false }
    return ([IO.File]::ReadAllText($Marker).Trim() -eq $Expected)
}

function Set-InstallMarker {
    param([Parameter(Mandatory = $true)][string]$Directory, [Parameter(Mandatory = $true)][string]$Expected)
    [IO.File]::WriteAllText((Join-Path $Directory '.bon-installed'), $Expected, [Text.Encoding]::ASCII)
}

function Stop-RepositoryServers {
    # A running llama-server from this folder locks the runtime files that are about to be replaced.
    $Prefix = [IO.Path]::GetFullPath($PrismRoot).TrimEnd('\') + '\'
    $Servers = @(Get-Process -Name 'llama-server' -ErrorAction SilentlyContinue | Where-Object {
        $_.Path -and [IO.Path]::GetFullPath($_.Path).StartsWith($Prefix, [StringComparison]::OrdinalIgnoreCase)
    })
    foreach ($Server in $Servers) {
        Write-Host "Stopping the running Bon model server (PID $($Server.Id)) so its files can be replaced ..."
        Stop-Process -Id $Server.Id -Force -ErrorAction SilentlyContinue
        try { $Server.WaitForExit(15000) | Out-Null } catch { }
    }
}

function Remove-StaleDownloads {
    # Keep only the archives the lock file still pins; older versions are no longer needed.
    $Wanted = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    $Names = @($PythonArchiveName, $PipArchiveName, $ToolLock.wix.archive, $ToolLock.msvc_runtime.archive) +
        @($ToolLock.runtime.archives | ForEach-Object { $_.filename }) +
        @($ToolLock.bootstrap_packages | ForEach-Object { $_.wheel }) + @($ToolLock.python_packages | ForEach-Object { $_.wheel })
    foreach ($Name in $Names) { $null = $Wanted.Add([string]$Name) }
    $Stale = @(Get-ChildItem -LiteralPath $DownloadRoot -File -Force -ErrorAction SilentlyContinue | Where-Object {
        $_.Extension -in @('.whl', '.zip', '.exe', '.partial') -and -not $Wanted.Contains($_.Name)
    })
    foreach ($File in $Stale) { Remove-Item -LiteralPath $File.FullName -Force -ErrorAction SilentlyContinue }
    if ($Stale.Count -gt 0) { Write-Host "Removed $($Stale.Count) downloaded file(s) that are no longer pinned." }
}

function Get-VerifiedDownload {
    param(
        [Parameter(Mandatory = $true)][string]$Uri,
        [Parameter(Mandatory = $true)][string]$Destination,
        [Parameter(Mandatory = $true)][string]$ExpectedSha256
    )

    if (Test-Path -LiteralPath $Destination -PathType Leaf) {
        if ((Get-Sha256 -Path $Destination) -eq $ExpectedSha256.ToUpperInvariant()) {
            return $Destination
        }
        Write-Warning "Ignoring a cached file with an unexpected checksum: $Destination"
    }

    $PartialPath = "$Destination.partial"
    if (Test-Path -LiteralPath $PartialPath -PathType Leaf) {
        if ((Get-Sha256 -Path $PartialPath) -eq $ExpectedSha256.ToUpperInvariant()) {
            Move-Item -LiteralPath $PartialPath -Destination $Destination -Force
            return $Destination
        }
    }
    Write-Host "Downloading $([IO.Path]::GetFileName($Destination)) ..."
    Invoke-WebRequest -Uri $Uri -OutFile $PartialPath -UseBasicParsing -TimeoutSec 3600
    $ActualSha256 = Get-Sha256 -Path $PartialPath
    if ($ActualSha256 -ne $ExpectedSha256.ToUpperInvariant()) {
        throw "SHA-256 mismatch for $Uri. Expected $ExpectedSha256; received $ActualSha256."
    }
    Move-Item -LiteralPath $PartialPath -Destination $Destination -Force
    return $Destination
}

function Get-VerifiedAsset {
    param(
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][string]$Uri,
        [Parameter(Mandatory = $true)][string]$ExpectedSha256
    )

    $DownloadedAsset = Join-Path $DownloadRoot $Name
    return Get-VerifiedDownload -Uri $Uri -Destination $DownloadedAsset -ExpectedSha256 $ExpectedSha256
}

function Get-PinnedWheel {
    param([Parameter(Mandatory = $true)][object]$Package)

    foreach ($Property in @('name', 'version', 'wheel', 'sha256')) {
        if ([string]::IsNullOrWhiteSpace([string]$Package.$Property)) {
            throw "The tool lock is missing '$Property' for package '$($Package.name)'."
        }
    }
    $WheelPath = Join-Path $DownloadRoot $Package.wheel
    if (Test-Path -LiteralPath $WheelPath -PathType Leaf) {
        if ((Get-Sha256 -Path $WheelPath) -eq $Package.sha256.ToUpperInvariant()) {
            return $WheelPath
        }
        Write-Warning "Ignoring a cached wheel with an unexpected checksum: $WheelPath"
    }

    $PackageName = [Uri]::EscapeDataString([string]$Package.name)
    $PackageVersion = [Uri]::EscapeDataString([string]$Package.version)
    $Metadata = Invoke-RestMethod -Uri "https://pypi.org/pypi/$PackageName/$PackageVersion/json" -TimeoutSec 60
    $Wheel = $Metadata.urls | Where-Object { $_.filename -eq $Package.wheel } | Select-Object -First 1
    if (-not $Wheel -or $Wheel.digests.sha256 -ne $Package.sha256) {
        throw "PyPI metadata did not match the pinned wheel and SHA-256 for $($Package.name)==$($Package.version)."
    }
    return Get-VerifiedDownload -Uri $Wheel.url -Destination $WheelPath -ExpectedSha256 $Package.sha256
}

function Install-PinnedWheels {
    # Make the environment contain exactly the pinned packages: install what is missing or at another
    # version, remove what is no longer pinned, and do nothing when everything already matches.
    param(
        [Parameter(Mandatory = $true)][string]$PythonExecutable,
        [Parameter(Mandatory = $true)][object[]]$Packages,
        [Parameter(Mandatory = $true)][string]$EnvironmentName
    )

    $Probe = "import importlib.metadata as m,json,re; print(json.dumps({re.sub(r'[-_.]+','-',d.metadata['Name']).lower(): d.version for d in m.distributions() if d.metadata['Name']}))"
    $ProbeText = Invoke-Native $PythonExecutable @('-c', $Probe)
    if ($LASTEXITCODE -ne 0) { throw "Could not list the packages installed in $EnvironmentName`: $ProbeText" }
    $Installed = @{}
    foreach ($Property in ($ProbeText | ConvertFrom-Json).PSObject.Properties) { $Installed[$Property.Name] = [string]$Property.Value }
    $Wanted = @{}
    foreach ($Package in $Packages) { $Wanted[(([string]$Package.name) -replace '[-_.]+', '-').ToLowerInvariant()] = $Package }
    $Stale = @($Installed.Keys | Where-Object { $_ -ne 'pip' -and -not $Wanted.ContainsKey($_) } | Sort-Object)
    $Missing = @($Wanted.Keys | Where-Object { $Installed[$_] -ne [string]$Wanted[$_].version } | Sort-Object | ForEach-Object { $Wanted[$_] })
    if ($Stale.Count -eq 0 -and $Missing.Count -eq 0) {
        Write-Host "All $($Packages.Count) pinned packages are already installed in $EnvironmentName."
        return
    }
    if ($Stale.Count -gt 0) {
        Write-Host "Removing packages that are no longer pinned from $EnvironmentName`: $($Stale -join ', ')"
        $UninstallText = Invoke-Native $PythonExecutable (@('-m', 'pip', 'uninstall', '--disable-pip-version-check', '-y') + $Stale)
        if ($LASTEXITCODE -ne 0) { throw "Could not remove outdated packages from $EnvironmentName`: $UninstallText" }
    }
    if ($Missing.Count -gt 0) {
        Write-Host "Installing $($Missing.Count) pinned package(s) into $EnvironmentName`: $(($Missing | ForEach-Object { "$($_.name) $($_.version)" }) -join ', ')"
        $WheelPaths = @($Missing | ForEach-Object { Get-PinnedWheel -Package $_ })
        $InstallText = Invoke-Native $PythonExecutable (@('-m', 'pip', 'install', '--disable-pip-version-check', '--no-compile', '--no-deps', '--no-index', '--force-reinstall') + $WheelPaths)
        if ($LASTEXITCODE -ne 0) { throw "Pinned wheel installation failed for $EnvironmentName`: $InstallText" }
    }
}

function Install-PipFromWheel {
    # pip is unpacked from its pinned wheel; files of another pip version are removed first.
    param([Parameter(Mandatory = $true)][string]$SitePackagesPath, [Parameter(Mandatory = $true)][string]$Archive)
    if (Test-Path -LiteralPath (Join-Path $SitePackagesPath "pip-$PipVersion.dist-info\RECORD") -PathType Leaf) { return }
    Get-ChildItem -LiteralPath $SitePackagesPath -Directory -Force | Where-Object { $_.Name -eq 'pip' -or $_.Name -like 'pip-*.dist-info' } |
        ForEach-Object { Remove-Item -LiteralPath $_.FullName -Recurse -Force }
    Expand-ZipArchive -Path $Archive -DestinationPath $SitePackagesPath
}

function Copy-MsvcRuntimeToPrism {
    # App-local DLLs must sit next to the inference executables before any of them is started.
    foreach ($File in $ToolLock.msvc_runtime.files) {
        $Destination = Join-Path $PrismRoot $File.file
        if (-not (Test-Path -LiteralPath $Destination -PathType Leaf) -or
            (Get-Sha256 -Path $Destination) -ne $File.sha256) {
            Copy-Item -LiteralPath (Join-Path $MsvcRoot $File.file) -Destination $Destination -Force
        }
    }
}

function Install-PortableMsvcRuntime {
    # Extract the signed redistributable; never run its system-wide installer.
    $MissingFiles = @($ToolLock.msvc_runtime.files | Where-Object {
        $FilePath = Join-Path $MsvcRoot $_.file
        -not (Test-Path -LiteralPath $FilePath -PathType Leaf) -or
            (Get-Sha256 -Path $FilePath) -ne $_.sha256
    })
    if ($MissingFiles.Count -gt 0) {
        $WixLock = $ToolLock.wix
        $DarkExe = Join-Path $WixRoot $WixLock.extractor
        if (-not (Test-Path -LiteralPath $DarkExe -PathType Leaf) -or
            (Get-Sha256 -Path $DarkExe) -ne $WixLock.extractor_sha256) {
            $WixArchive = Get-VerifiedAsset -Name $WixLock.archive -Uri $WixLock.url -ExpectedSha256 $WixLock.sha256
            Expand-ZipArchive -Path $WixArchive -DestinationPath $WixRoot
        }
        if ((Get-Sha256 -Path $DarkExe) -ne $WixLock.extractor_sha256) {
            throw 'The portable WiX extractor failed its checksum check.'
        }
        $MsvcLock = $ToolLock.msvc_runtime
        $MsvcArchive = Get-VerifiedAsset -Name $MsvcLock.archive -Uri $MsvcLock.url -ExpectedSha256 $MsvcLock.sha256
        $Signature = Get-AuthenticodeSignature -LiteralPath $MsvcArchive
        if ($Signature.Status -ne 'Valid' -or $Signature.SignerCertificate.Subject -notmatch 'O=Microsoft Corporation') {
            throw 'The Visual C++ redistributable did not have a valid Microsoft signature.'
        }
        $ExtractionRoot = Join-Path $DownloadRoot "msvc-extract-$($MsvcLock.version)"
        $RuntimeFiles = Join-Path $ExtractionRoot 'runtime-files'
        New-Item -ItemType Directory -Path $ExtractionRoot, $RuntimeFiles -Force | Out-Null
        Write-Host 'Extracting portable Visual C++ DLLs (no global installer or administrator access) ...'
        & $DarkExe -nologo $MsvcArchive -x $ExtractionRoot
        if ($LASTEXITCODE -ne 0) { throw 'WiX could not extract the Visual C++ redistributable.' }
        $CabPath = Join-Path $ExtractionRoot $MsvcLock.cab
        & (Join-Path $env:SystemRoot 'System32\expand.exe') '-F:*' $CabPath $RuntimeFiles | Out-Null
        if ($LASTEXITCODE -ne 0) { throw 'Could not expand the Visual C++ runtime cabinet.' }
        foreach ($File in $MsvcLock.files) {
            $ExtractedFile = Join-Path $RuntimeFiles "$($File.file)_amd64"
            if (-not (Test-Path -LiteralPath $ExtractedFile -PathType Leaf) -or
                (Get-Sha256 -Path $ExtractedFile) -ne $File.sha256) {
                throw "Extracted Visual C++ DLL failed its pinned checksum: $($File.file)"
            }
            Copy-Item -LiteralPath $ExtractedFile -Destination (Join-Path $MsvcRoot $File.file) -Force
        }
        Copy-Item -LiteralPath (Join-Path $ExtractionRoot 'UX\thm.wxl') -Destination (Join-Path $MsvcRoot 'vendor-license-reference.xml') -Force
        [IO.File]::WriteAllText((Join-Path $MsvcRoot 'LICENSE-SOURCE.txt'),
            "Microsoft Visual C++ Runtime $($MsvcLock.version)`r`nOriginal package: $($MsvcLock.url)`r`nApplicable terms: $($MsvcLock.license_url)`r`nThese binaries are not licensed under Bon's MIT license.`r`n", [Text.Encoding]::UTF8)
    } else {
        Write-Host 'The pinned portable Visual C++ runtime is already installed.'
    }
    Copy-MsvcRuntimeToPrism
}

function Add-RepositoryToUserPath {
    $UserPath = [Environment]::GetEnvironmentVariable('Path', 'User')
    $PathEntries = @()
    if (-not [string]::IsNullOrWhiteSpace($UserPath)) {
        $PathEntries = @($UserPath -split ';' | ForEach-Object { $_.Trim().Trim('"').TrimEnd('\') })
    }
    $NormalizedRoot = $RepoRoot.TrimEnd('\')
    $AlreadyRegistered = $PathEntries | Where-Object { $_ -ieq $NormalizedRoot }
    if (-not $AlreadyRegistered) {
        $NewUserPath = if ([string]::IsNullOrWhiteSpace($UserPath)) { $RepoRoot } else { "$UserPath;$RepoRoot" }
        if ($NewUserPath.Length -gt 30000) {
            throw 'The user PATH is too long to safely add this repository.'
        }
        [Environment]::SetEnvironmentVariable('Path', $NewUserPath, 'User')
        Write-Host 'Added the repository root to the user PATH.'
    } else {
        Write-Host 'The repository root is already present in the user PATH.'
    }

    if (-not (@($env:Path -split ';') | Where-Object { $_.Trim().Trim('"').TrimEnd('\') -ieq $NormalizedRoot })) {
        $env:Path = "$env:Path;$RepoRoot"
    }
}

try {
    if ($env:OS -ne 'Windows_NT' -or -not [Environment]::Is64BitOperatingSystem) {
        throw 'This setup currently requires 64-bit Windows.'
    }
    if (Update-Repository) {
        # The setup script itself may have changed: run the updated copy and stop this one.
        $Forward = @('-NoLogo', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $PSCommandPath, '-SkipUpdate')
        if ($SkipPathRegistration) { $Forward += '-SkipPathRegistration' }
        if ($SkipModel) { $Forward += '-SkipModel' }
        & (Join-Path $PSHOME 'powershell.exe') @Forward
        exit $LASTEXITCODE
    }
    # Do not resolve a same-named module from a parent PowerShell's module path.
    Import-Module (Join-Path $PSHOME 'Modules\Microsoft.PowerShell.Security\Microsoft.PowerShell.Security.psd1') -ErrorAction Stop
    Write-Host 'UNATTENDED SETUP: upstream terms are acknowledged and accepted by the installing operator.'
    Write-Host 'Run this setup only if you accept the following applicable terms; no acceptance prompt will be shown.'
    Write-Host 'Bon source: MIT (LICENSE). External components retain their own licenses; see THIRD-PARTY-NOTICES.md.'
    Write-Host "NVIDIA CUDA $($ToolLock.runtime.cuda_version): $($ToolLock.runtime.cuda_eula_url)"
    Write-Host "Microsoft Visual C++ Runtime: $($ToolLock.msvc_runtime.license_url)"
    Write-Host "WiX extractor (MS-RL): $($ToolLock.wix.license_url)"
    Write-Host "Python: $($ToolLock.python.license_url)"
    Write-Host 'Bonsai model (Apache-2.0): https://huggingface.co/prism-ml/Ternary-Bonsai-2.5-27B-GGUF'
    Write-Host 'This notice does not waive upstream obligations, certify redistribution rights, or record individual consent.'
    foreach ($RequiredFile in @('bon.cmd', 'setup-repo-win.cmd', 'tools\tool-lock.json')) {
        if (-not (Test-Path -LiteralPath (Join-Path $RepoRoot $RequiredFile) -PathType Leaf)) {
            throw "Required source file is missing: $RequiredFile"
        }
    }
    $BonSourceFile = Join-Path (Join-Path $RepoRoot $ToolLock.layout.scripts_dir) 'bon.py'
    if (-not (Test-Path -LiteralPath $BonSourceFile -PathType Leaf)) {
        throw "Required application source is missing: $BonSourceFile"
    }
    $InstructionsPath = Join-Path (Join-Path $RepoRoot $ToolLock.layout.instructions_dir) 'bon-general-assistant.md'
    if (-not (Test-Path -LiteralPath $InstructionsPath -PathType Leaf)) {
        throw "Required system instructions are missing: $InstructionsPath"
    }

    $DriveRoot = [IO.Path]::GetPathRoot($RepoRoot)
    $FreeBytes = ([IO.DriveInfo]::new($DriveRoot)).AvailableFreeSpace
    $ModelRoot = Join-Path $RepoRoot $ToolLock.layout.model_dir
    $DefaultModelLock = $ToolLock.models.tags.PSObject.Properties[$ToolLock.models.default].Value
    $DefaultModelFile = Get-Item -LiteralPath (Join-Path $ModelRoot $DefaultModelLock.file) -ErrorAction SilentlyContinue
    # The model is the large download; once it is present a rerun needs little space.
    $RequiredBytes = if ($SkipModel -or ($DefaultModelFile -and $DefaultModelFile.Length -eq [int64]$DefaultModelLock.size)) { 1GB } else { 9GB }
    if ($FreeBytes -lt $RequiredBytes) {
        throw ('At least {0:N0} GiB of free space is required; {1:N2} GiB is available.' -f ($RequiredBytes / 1GB), ($FreeBytes / 1GB))
    }

    New-Item -ItemType Directory -Path $ToolsRoot, $DownloadRoot, $PythonRoot, $PrismRoot, $ModelRoot, $MsvcRoot, $WixRoot -Force | Out-Null
    Install-PortableMsvcRuntime

    $PythonVersionText = ''
    if (Test-Path -LiteralPath $PythonExe -PathType Leaf) {
        $PythonVersionText = (& $PythonExe --version 2>&1 | Out-String).Trim()
    }
    if ($PythonVersionText -ne "Python $PythonVersion" -or -not (Test-InstallMarker -Directory $PythonRoot -Expected $PythonArchiveSha256)) {
        $PythonArchive = Get-VerifiedDownload -Uri $PythonArchiveUrl -Destination (Join-Path $DownloadRoot $PythonArchiveName) -ExpectedSha256 $PythonArchiveSha256
        if (Test-Path -LiteralPath $PythonRoot -PathType Container) {
            $ResolvedPythonRoot = [IO.Path]::GetFullPath((Resolve-Path -LiteralPath $PythonRoot).Path)
            $ResolvedExpectedPythonRoot = [IO.Path]::GetFullPath((Join-Path $ToolsRoot $ToolLock.layout.python_dir))
            if (-not [StringComparer]::OrdinalIgnoreCase.Equals($ResolvedPythonRoot, $ResolvedExpectedPythonRoot)) {
                throw "Refusing to replace a Python directory outside the pinned tools location: $ResolvedPythonRoot"
            }
            Get-ChildItem -LiteralPath $PythonRoot -Force | Remove-Item -Recurse -Force
        }
        Expand-ZipArchive -Path $PythonArchive -DestinationPath $PythonRoot
        Set-InstallMarker -Directory $PythonRoot -Expected $PythonArchiveSha256
    } else {
        Write-Host "Portable Python $PythonVersion is already installed."
    }
    if (-not (Test-Path -LiteralPath $PythonExe -PathType Leaf)) {
        throw "The embedded Python archive did not create the expected interpreter: $PythonExe"
    }

    $PythonPth = Join-Path $PythonRoot $ToolLock.python.pth_file
    $PythonStdlib = Join-Path $PythonRoot $ToolLock.python.stdlib_archive
    if (-not (Test-Path -LiteralPath $PythonPth -PathType Leaf) -or -not (Test-Path -LiteralPath $PythonStdlib -PathType Leaf)) {
        throw 'The embedded Python archive is missing its expected path configuration or standard library.'
    }
    $PthLines = @(Get-Content -LiteralPath $PythonPth | Where-Object { $_ -ne 'Lib\site-packages' -and $_ -ne 'import site' })
    $PthLines += 'Lib\site-packages'
    $PthLines += 'import site'
    Set-FileText -Path $PythonPth -Text (($PthLines -join "`r`n") + "`r`n")

    $PythonVersionText = (& $PythonExe --version 2>&1 | Out-String).Trim()
    if ($PythonVersionText -ne "Python $PythonVersion") {
        throw "Unexpected Python version: $PythonVersionText"
    }

    $SitePackages = Join-Path $PythonRoot 'Lib\site-packages'
    New-Item -ItemType Directory -Path $SitePackages -Force | Out-Null
    $BytecodePolicyFile = Join-Path $SitePackages 'disable-bytecode.pth'
    Set-FileText -Path $BytecodePolicyFile -Text "import sys; sys.dont_write_bytecode = True`r`n"
    $BytecodeDisabled = (& $PythonExe -c "import sys; print(sys.dont_write_bytecode)" 2>&1 | Out-String).Trim()
    if ($LASTEXITCODE -ne 0 -or $BytecodeDisabled -ne 'True') {
        throw 'The portable Python runtime did not disable bytecode writes.'
    }
    $PipArchive = Join-Path $DownloadRoot $PipArchiveName
    if (-not (Test-Path -LiteralPath $PipArchive -PathType Leaf) -or (Get-Sha256 -Path $PipArchive) -ne $PipArchiveSha256.ToUpperInvariant()) {
        # Ask PyPI only when the verified wheel is not already in the download folder.
        $PipMetadata = Invoke-RestMethod -Uri "https://pypi.org/pypi/pip/$PipVersion/json" -TimeoutSec 60
        $PipWheel = $PipMetadata.urls | Where-Object { $_.filename -eq $PipWheelName } | Select-Object -First 1
        if (-not $PipWheel -or $PipWheel.digests.sha256 -ne $PipArchiveSha256) {
            throw 'The pinned pip wheel metadata did not match its expected SHA-256.'
        }
        $PipArchive = Get-VerifiedDownload -Uri $PipWheel.url -Destination $PipArchive -ExpectedSha256 $PipArchiveSha256
    }
    Install-PipFromWheel -SitePackagesPath $SitePackages -Archive $PipArchive

    $PreviousErrorActionPreference = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    $PipVersionText = (& $PythonExe -m pip --version 2>&1 | Out-String).Trim()
    $PipExitCode = $LASTEXITCODE
    $ErrorActionPreference = $PreviousErrorActionPreference
    if ($PipExitCode -ne 0 -or $PipVersionText -notmatch "pip $([regex]::Escape($PipVersion))") {
        throw "Could not bootstrap pip from the pinned embedded wheel: $PipVersionText"
    }

    Install-PinnedWheels -PythonExecutable $PythonExe -Packages $ToolLock.bootstrap_packages -EnvironmentName 'the embedded Python bootstrap'

    $VenvEntry = Get-Item -LiteralPath $VenvRoot -Force -ErrorAction SilentlyContinue
    if ($VenvEntry -and (($VenvEntry.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0)) {
        $VenvTarget = [IO.Path]::GetFullPath([string]$VenvEntry.Target)
        $ExpectedVenvTarget = [IO.Path]::GetFullPath($PythonRoot)
        if (-not [StringComparer]::OrdinalIgnoreCase.Equals($VenvTarget, $ExpectedVenvTarget)) {
            throw "Refusing to replace an unmanaged .venv reparse point: $VenvRoot -> $VenvTarget"
        }
        [IO.Directory]::Delete($VenvRoot, $false)
        $VenvEntry = $null
    }
    if ($VenvEntry -and -not (Test-Path -LiteralPath (Join-Path $VenvRoot 'pyvenv.cfg') -PathType Leaf)) {
        throw "The .venv directory exists but is not a managed virtual environment: $VenvRoot"
    }
    if ($VenvEntry) {
        $PreviousVenvVersion = ''
        if (Test-Path -LiteralPath $VenvPythonExe -PathType Leaf) {
            $PreviousVenvVersion = (& $VenvPythonExe --version 2>&1 | Out-String).Trim()
        }
        if ($PreviousVenvVersion -ne "Python $PythonVersion") {
            Write-Host "Rebuilding the managed .venv for Python $PythonVersion ..."
            Remove-Item -LiteralPath $VenvRoot -Recurse -Force
            $VenvEntry = $null
        }
    }
    if (-not $VenvEntry) {
        Write-Host 'Creating the independent repo-local .venv ...'
        & $PythonExe -m virtualenv --no-download --no-seed --copies --app-data (Join-Path $DownloadRoot 'virtualenv') --python $PythonExe $VenvRoot
        if ($LASTEXITCODE -ne 0) { throw "Could not create .venv (exit code $LASTEXITCODE)." }
    }
    if (-not (Test-Path -LiteralPath $VenvPythonExe -PathType Leaf)) {
        throw "The virtual environment did not create its interpreter: $VenvPythonExe"
    }

    $VenvScripts = Join-Path $VenvRoot 'Scripts'
    $VenvStdlib = Join-Path $VenvScripts $ToolLock.python.stdlib_archive
    if (-not (Test-Path -LiteralPath $VenvStdlib -PathType Leaf)) {
        throw "The virtual environment is missing its embedded standard library: $VenvStdlib"
    }
    $VenvPth = Join-Path $VenvScripts $ToolLock.python.pth_file
    $VenvPthLines = @($ToolLock.python.stdlib_archive, '.', '..\Lib\site-packages', 'import site')
    Set-FileText -Path $VenvPth -Text (($VenvPthLines -join "`r`n") + "`r`n")
    $VenvSitePackages = Join-Path $VenvRoot 'Lib\site-packages'
    New-Item -ItemType Directory -Path $VenvSitePackages -Force | Out-Null
    Install-PipFromWheel -SitePackagesPath $VenvSitePackages -Archive $PipArchive
    $VenvBytecodePolicy = Join-Path $VenvSitePackages 'disable-bytecode.pth'
    Set-FileText -Path $VenvBytecodePolicy -Text "import sys; sys.dont_write_bytecode = True`r`n"

    $VenvVersionText = (& $VenvPythonExe --version 2>&1 | Out-String).Trim()
    if ($VenvVersionText -ne "Python $PythonVersion") {
        throw "The .venv uses an unexpected Python version: $VenvVersionText"
    }
    $VenvIsolation = @(& $VenvPythonExe -c "import sys; print(sys.dont_write_bytecode); print(any('AppData' in p for p in sys.path))" 2>&1)
    if ($LASTEXITCODE -ne 0 -or $VenvIsolation.Count -ne 2 -or [string]$VenvIsolation[0] -ne 'True' -or [string]$VenvIsolation[1] -ne 'False') {
        throw "The .venv failed bytecode or portable-path isolation checks: $($VenvIsolation -join '; ')"
    }

    Install-PinnedWheels -PythonExecutable $VenvPythonExe -Packages $ToolLock.python_packages -EnvironmentName '.venv'
    $ErrorActionPreference = 'Continue'
    & $VenvPythonExe -c "import huggingface_hub; print('huggingface_hub', huggingface_hub.__version__)"
    $HubImportExitCode = $LASTEXITCODE
    $ErrorActionPreference = $PreviousErrorActionPreference
    if ($HubImportExitCode -ne 0) {
        throw 'huggingface_hub could not be imported by the repo-local .venv.'
    }

    $PrismVersion = ''
    $PreviousErrorActionPreference = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    if (Test-Path -LiteralPath $PrismServer -PathType Leaf) {
        $PrismVersion = (& $PrismServer --version 2>&1 | Out-String).Trim()
        $PrismExitCode = $LASTEXITCODE
    } else {
        $PrismExitCode = 1
    }
    $ErrorActionPreference = $PreviousErrorActionPreference
    $PrismBinaryLock = $ToolLock.runtime.archives[0]
    $CudaRuntimeLock = $ToolLock.runtime.archives[1]
    $PrismMarker = "$($PrismBinaryLock.sha256) $($CudaRuntimeLock.sha256)".ToUpperInvariant()
    if ($PrismExitCode -ne 0 -or $PrismVersion -notmatch [regex]::Escape($ToolLock.runtime.version_contains) -or
        -not (Test-InstallMarker -Directory $PrismRoot -Expected $PrismMarker)) {
        $PrismArchive = Get-VerifiedAsset -Name $PrismBinaryLock.filename -Uri "$PrismReleaseUrl/$($PrismBinaryLock.filename)" -ExpectedSha256 $PrismBinaryLock.sha256
        $CudaArchive = Get-VerifiedAsset -Name $CudaRuntimeLock.filename -Uri "$PrismReleaseUrl/$($CudaRuntimeLock.filename)" -ExpectedSha256 $CudaRuntimeLock.sha256
        # Start from an empty runtime folder so files from a previous CUDA/runtime version cannot linger.
        Stop-RepositoryServers
        if ((Test-Path -LiteralPath $PrismRoot -PathType Container) -and ([IO.Path]::GetFullPath($PrismRoot) -eq [IO.Path]::GetFullPath((Join-Path $ToolsRoot $ToolLock.layout.runtime_dir)))) {
            Get-ChildItem -LiteralPath $PrismRoot -Force | Remove-Item -Recurse -Force
        }
        Expand-ZipArchive -Path $PrismArchive -DestinationPath $PrismRoot
        Expand-ZipArchive -Path $CudaArchive -DestinationPath $PrismRoot
        Copy-MsvcRuntimeToPrism
        if (-not (Test-Path -LiteralPath $PrismServer -PathType Leaf)) {
            throw "The Prism archive did not contain llama-server.exe at the expected path: $PrismServer"
        }
        $ErrorActionPreference = 'Continue'
        $PrismVersion = (& $PrismServer --version 2>&1 | Out-String).Trim()
        $PrismExitCode = $LASTEXITCODE
        $ErrorActionPreference = $PreviousErrorActionPreference
        if ($PrismExitCode -ne 0 -or $PrismVersion -notmatch [regex]::Escape($ToolLock.runtime.version_contains)) {
            throw "The Prism runtime failed its version check: $PrismVersion"
        }
        Set-InstallMarker -Directory $PrismRoot -Expected $PrismMarker
    } else {
        Write-Host 'The pinned Prism CUDA runtime is already installed.'
    }

    $RuntimeLicenseExe = Join-Path $PrismRoot $ToolLock.runtime.license_executable
    if (-not (Test-Path -LiteralPath $RuntimeLicenseExe -PathType Leaf)) {
        throw "The runtime license-report executable is missing: $RuntimeLicenseExe"
    }
    $ErrorActionPreference = 'Continue'
    $RuntimeLicenseText = (& $RuntimeLicenseExe licenses 2>&1 | Out-String)
    $RuntimeLicenseExitCode = $LASTEXITCODE
    $ErrorActionPreference = $PreviousErrorActionPreference
    if ($RuntimeLicenseExitCode -ne 0 -or $RuntimeLicenseText -notmatch 'License for llama.cpp') {
        throw 'The pinned inference runtime could not report its bundled license notices.'
    }
    Set-FileText -Path (Join-Path $PrismRoot 'THIRD-PARTY-LICENSES.txt') -Text $RuntimeLicenseText -Encoding ([Text.UTF8Encoding]::new($false))

    $DriverVersion = ''
    try { $DriverVersion = (& nvidia-smi.exe --query-gpu=driver_version --format=csv,noheader 2>$null | Select-Object -First 1) } catch { }
    if ($DriverVersion -and [version]($DriverVersion.Trim()) -lt [version]'580.0') {
        Write-Warning "NVIDIA driver $DriverVersion is older than 580, which CUDA 13 needs; update the driver or Bon will run on CPU."
    }
    $ErrorActionPreference = 'Continue'
    $DeviceList = (& $PrismServer --list-devices 2>&1 | Out-String).Trim()
    $DeviceExitCode = $LASTEXITCODE
    $ErrorActionPreference = $PreviousErrorActionPreference
    if ($DeviceExitCode -eq 0 -and $DeviceList -match 'CUDA\d+:') {
        Write-Host $DeviceList
    } else {
        Write-Warning "The Prism runtime did not report a CUDA device. The model can still run on CPU, but GPU acceleration may be unavailable. $DeviceList"
    }

    $ConfiguredDefault = (& $VenvPythonExe -c "import runpy,sys; print(runpy.run_path(sys.argv[1])['DEFAULT_MODEL_TAG'])" $BonSourceFile 2>&1 | Out-String).Trim()
    $DefaultModelTag = $ToolLock.models.default
    if ($LASTEXITCODE -ne 0 -or $ConfiguredDefault -ne $DefaultModelTag -or -not $ToolLock.models.tags.PSObject.Properties[$DefaultModelTag]) {
        throw "The application default model '$ConfiguredDefault' does not match the lock file default '$DefaultModelTag' or is not a known tag."
    }
    if ($SkipModel) {
        Write-Host "Model download skipped (-SkipModel); run later: bon pull $DefaultModelTag"
    } else {
        & $VenvPythonExe $BonSourceFile pull $DefaultModelTag
        if ($LASTEXITCODE -ne 0) {
            throw "The default $DefaultModelTag model download/verification failed with exit code $LASTEXITCODE. Rerun setup to resume."
        }
    }
    Remove-StaleDownloads

    foreach ($BytecodeRoot in @($PythonRoot, $VenvRoot)) {
        $BytecodeCaches = @(Get-ChildItem -LiteralPath $BytecodeRoot -Directory -Filter '__pycache__' -Recurse -Force -ErrorAction SilentlyContinue)
        foreach ($BytecodeCache in $BytecodeCaches) {
            Remove-Item -LiteralPath $BytecodeCache.FullName -Recurse -Force
        }
    }

    if (-not $SkipPathRegistration) {
        Add-RepositoryToUserPath
    }

    Write-Host ''
    Write-Host 'Setup completed.'
    Write-Host "Default model: $DefaultModelTag ($(if ($SkipModel) { 'not downloaded' } else { 'installed' }))."
    Write-Host 'Other models are not pulled automatically; list them with: bon --help, then: bon pull <tag>'
    Write-Host 'Start chatting with: bon'
    if (-not $SkipPathRegistration) {
        Write-Host 'Open a new terminal before using the bon command from another directory.'
    }
} catch {
    [Console]::Error.WriteLine("[ERROR] $($_.Exception.Message)")
    exit 1
}

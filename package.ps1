param(
    [bool]$GenBase = $true,
    [bool]$GenGDIPlus = $true,
    [bool]$GenWinXPDlls = $true
)

function Merge-RegFiles {
    param(
        [Parameter(Mandatory = $true)]
        [string[]]$RegFiles,

        [Parameter(Mandatory = $true)]
        [string]$OutputFile
    )

    $MergedLines = [System.Collections.Generic.List[string]]::new()
    $MergedLines.Add("REGEDIT4")
    $MergedLines.Add("")

    foreach ($File in $RegFiles) {
        if (-not (Test-Path $File)) {
            throw "Registry file not found: $File"
        }

        # ReadAllLines automatically strips UTF-8/UTF-16 BOMs and splits on both LF and CRLF
        $Lines = [System.IO.File]::ReadAllLines((Resolve-Path $File))

        foreach ($Line in $Lines) {
            # Skip duplicate REGEDIT4 / Windows Registry Editor headers from individual files
            if ($Line.Trim() -match "^(REGEDIT4|Windows Registry Editor Version 5\.00)$") {
                continue
            }
            $MergedLines.Add($Line)
        }

        # Add a blank separator line between merged files
        $MergedLines.Add("")
    }

    # Ensure at least two trailing blank lines at EOF for Win98 real-mode REGEDIT.EXE
    $MergedLines.Add("")

    # Join explicitly with Windows CRLF (`r`n) and write as pure ASCII (no BOM)
    $FinalContent = ($MergedLines -join "`r`n")
    [System.IO.File]::WriteAllText($OutputFile, $FinalContent, [System.Text.Encoding]::ASCII)
}


function CreateFloppyDOS {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Files,

        [Parameter(Mandatory = $true)]
        [string]$OutputFile,

        [Parameter(Mandatory = $true)]
        [string]$BootBinPath,

        [Parameter(Mandatory = $true)]
        [string]$DosSource
    )

    # 1. Ensure output directory exists and remove any locked/existing image
    $OutDir = Split-Path -Path $OutputFile -Parent
    if ($OutDir -and -not (Test-Path $OutDir)) {
        New-Item -ItemType Directory -Path $OutDir -Force | Out-Null
    }
    if (Test-Path $OutputFile) {
        Remove-Item -Path $OutputFile -Force
    }

    # 2. Copy DOS system files to root of staging folder
    Copy-Item -Path (Join-Path $DosSource "*.SYS") -Destination $Files -Force

    # 3. Strip trailing backslash so C-runtime quote parsing doesn't break
    $CleanFiles = $Files.TrimEnd('\')

    .\bfi.exe -t=144 "-f=$OutputFile" "-b=$BootBinPath" "$CleanFiles"
}

function GenerateAutoexec {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$OutputFile,

        [Parameter(Mandatory = $true)]
        [string]$FloppyDescription
    )

    $mainText = "KernelEx All-In-One Boot Disk"
    $equalCount = [Math]::Max($FloppyDescription.Length, $mainText.Length) + 4
    $equalLine = "=" * $equalCount

    $resolvedOutput = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputFile)
    $content = @(
        "@ECHO OFF"
        "DOSLFN"
        "CLS"
        "ECHO $equalLine"
        "ECHO   KernelEx All-In-One Boot Disk"
        "ECHO   $FloppyDescription"
        "ECHO $equalLine"
        "ECHO."
        ""
        "INKEY /K""YN"" Install KernelEx to C:\WINDOWS now? [Y/N]: %%CHOICE"
        "IF ""%CHOICE"" == ""Y"" CALL A:\INSTALL.BTM"
    )

    $content | Out-File -FilePath $resolvedOutput -Encoding ASCII -Force
}

function GenerateInstallBTM {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$OutputPath,

        [Parameter(Mandatory = $true)]
        [string]$Description
    )

    $content = [System.IO.File]::ReadAllText((Join-Path -Path $SourceDir -ChildPath "install.btm"))
    $content = $content -replace "{{DESCRIPTION}}", $Description

    $OutputFile = Join-Path -Path $OutputPath -ChildPath "INSTALL.BTM"
    [System.IO.File]::WriteAllText($OutputFile, $content, [System.Text.Encoding]::ASCII)
}

function New-PayloadCab {
    param(
        [Parameter(Mandatory = $true)]
        [string]$SourceDir,

        [Parameter(Mandatory = $true)]
        [string]$CabFile
    )

    $ResolvedPayload = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($SourceDir)
    $outDir = Split-Path -Path $CabFile -Parent
    $cabName = Split-Path -Path $CabFile -Leaf

    if (-Not (Test-Path $ResolvedPayload)) {
        Write-Error "Payload directory '$ResolvedPayload' does not exist."
        exit 1
    }

    if (-Not (Test-Path $outDir)) {
        New-Item -ItemType Directory -Path $outDir | Out-Null
    }

    $TempDir = Join-Path ([System.IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())
    New-Item -ItemType Directory -Path $TempDir -Force | Out-Null
    $DdfPath = Join-Path $TempDir "payload.ddf"

    try {
        # DDF Header configured for DOS/Win9x EXTRACT.EXE compatibility (MSZIP)
        $DdfLines = [System.Collections.Generic.List[string]]::new()
        $DdfLines.Add(".OPTION EXPLICIT")
        $DdfLines.Add(".Set CabinetNameTemplate=$CabName")
        $DdfLines.Add(".Set DiskDirectoryTemplate=`"$OutDir`"")
        $DdfLines.Add(".Set Cabinet=ON")
        $DdfLines.Add(".Set Compress=ON")
        $DdfLines.Add(".Set CompressionType=LZX")
        $DdfLines.Add(".Set CompressionMemory=21")
        $DdfLines.Add(".Set MaxDiskSize=0")
        $DdfLines.Add(".Set InfFileName=NUL")
        $DdfLines.Add(".Set RptFileName=NUL")


        $AllFiles = Get-ChildItem -Path $ResolvedPayload -File -Recurse
        $GroupedByDir = $AllFiles | Group-Object {
            $RelDir = $_.DirectoryName.Substring($ResolvedPayload.Length).TrimStart('\')
            $RelDir
        }

        foreach ($Group in $GroupedByDir) {
            $DdfLines.Add(".Set DestinationDir=`"$($Group.Name)`"")
            foreach ($File in $Group.Group) {
                $DdfLines.Add("`"$($File.FullName)`"")
            }
        }

        [System.IO.File]::WriteAllLines($DdfPath, $DdfLines, [System.Text.Encoding]::ASCII)

        # Run makecab silently
        $MakeCabArgs = @("/V0", "/F", "`"$DdfPath`"")
        $Process = Start-Process -FilePath "makecab.exe" -ArgumentList $MakeCabArgs -NoNewWindow -Wait -PassThru

        if ($Process.ExitCode -ne 0) {
            throw "makecab.exe failed with exit code $($Process.ExitCode)"
        }
    }
    finally {
        Remove-Item -Path $TempDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}


Write-Host "KernelEx packaging script" -ForegroundColor Green
Write-Host "=============================" -ForegroundColor Green
Write-Host "This script will package KernelEx and its updates/DLLs into floppies" -ForegroundColor Blue
Write-Host "for a Windows 98 or Windows ME installation." -ForegroundColor Blue

# Paths
$SourceDir = ".\src"
$BuildDir = ".\build"

if (-Not (Test-Path $SourceDir)) {
    Write-Error "Source directory '$SourceDir' does not exist."
    exit 1
}

if (-Not (Test-Path $BuildDir)) {
    New-Item -ItemType Directory -Path $BuildDir | Out-Null
} else {
    Write-Host
    Write-Host "Cleaning build directory '$BuildDir'..." -ForegroundColor DarkGray
    Get-ChildItem -Path $BuildDir -Recurse | Remove-Item -Force -Recurse
}

Write-Host
Write-Host "Floppies to generate:" -ForegroundColor Yellow

if ($GenBase) {
    Write-Host "  - Base package (KernelEx and updates)" -ForegroundColor Yellow
}
if ($GenGDIPlus) {
    Write-Host "  - GDI+ package (From WinXP, too big to fit on the XP DLLs floppy)" -ForegroundColor Yellow
}
if ($GenWinXPDlls) {
    Write-Host "  - Windows XP DLLs package" -ForegroundColor Yellow
    Write-Host "    (dbghelp, iphlpapi, and winhttp. psapi, userenv, and uxtheme are packaged in base.)" -ForegroundColor DarkGray
}

if (-Not ($GenBase -or $GenGDIPlus -or $GenWinXPDlls)) {
    Write-Host "No floppies selected for generation. Exiting." -ForegroundColor Red
    exit 0
}

$RegFolder = Join-Path -Path $SourceDir -ChildPath "reg"

$Descriptions = @{
    "base" = "Base Package (KernelEx and updates)"
    "gdiplus" = "GDI+ Package"
    "winxp_dlls" = "Windows XP DLLs Package"
}
$PackageRegFiles = @{
    "base" = @("acf", "krnlxpsh", "krnlxshl", "mprserv", "softkrnx", "uninstkx", "vkrnlex")
    "gdiplus" = @("gdiplus")
    "winxp_dlls" = @("dlls")
}

$ToPackage = @()
if ($GenBase) { $ToPackage += "base" }
if ($GenGDIPlus) { $ToPackage += "gdiplus" }
if ($GenWinXPDlls) { $ToPackage += "winxp_dlls" }

foreach ($Package in $ToPackage) {
    Write-Host
    Write-Host "Generating $($Descriptions[$Package]) floppy..." -ForegroundColor Green

    
    $PackageFolder = Join-Path -Path $BuildDir -ChildPath $Package
    if (-Not (Test-Path $PackageFolder)) {
        New-Item -ItemType Directory -Path $PackageFolder | Out-Null
    }

    if (Test-Path $PackageFolder) {
        Remove-Item -Path $PackageFolder -Recurse -Force
    }
    New-Item -ItemType Directory -Path $PackageFolder | Out-Null


    $SourceSubDir = Join-Path -Path $SourceDir -ChildPath $Package

    # Merge registry files for this package
    $RegFilesNames = $PackageRegFiles[$Package]
    $RegFiles = $RegFilesNames | ForEach-Object { Join-Path -Path $RegFolder -ChildPath "$_.reg" }
    $RegOutput = Join-Path -Path $PackageFolder -ChildPath "kex.reg"

    Merge-RegFiles -RegFiles $RegFiles -OutputFile $RegOutput

    $SharedDir = Join-Path -Path $SourceDir -ChildPath "shared"
    Copy-Item -Path (Join-Path $SharedDir "*") -Destination $PackageFolder -Recurse -Force

    GenerateAutoexec -OutputFile (Join-Path -Path $PackageFolder -ChildPath "autoexec.bat") `
        -FloppyDescription $Descriptions[$Package]
    GenerateInstallBTM -OutputPath $PackageFolder -Description $Descriptions[$Package]

    New-PayloadCab -SourceDir (Join-Path -Path $SourceSubDir -ChildPath "payload") `
        -CabFile (Join-Path -Path $PackageFolder -ChildPath "payload.cab")
    CreateFloppyDOS -Files $PackageFolder `
        -OutputFile (Join-Path -Path $BuildDir -ChildPath ("KernelEx_" + ($Package.ToUpper()) + ".img")) `
        -BootBinPath (Join-Path -Path $SourceDir -ChildPath "dos\boot.bin") `
        -DosSource (Join-Path -Path $SourceDir -ChildPath "dos")
}
<#
.SYNOPSIS
  Copy the Qualcomm firmware blobs a Linux boot of the Surface Pro 9 5G (SC8280XP, "Arcata")
  needs out of the Windows DriverStore, laid out the way Linux expects them.

.DESCRIPTION
  READ-ONLY ON WINDOWS. The script only *reads* from C:\Windows\System32\DriverStore\FileRepository
  and only *writes* into the destination folder you give it (by default the ARCATAFW partition of the
  Arcata USB stick, found by its volume label). It never modifies, moves, renames or deletes anything
  under Windows, never touches the registry, services, drivers, BCD/boot entries or EFI variables, and
  needs no administrator rights.

  Output layout (relative to the destination):
    firmware\qcom\sc8280xp\MICROSOFT\SurfacePro9\qcdxkmsuc8280.mbn   GPU zap shader   (DT: &gpu_zap_shader)
    firmware\qcom\sc8280xp\MICROSOFT\SurfacePro9\qcadsp8280.mbn      ADSP             (DT: &remoteproc_adsp)
    firmware\qcom\sc8280xp\MICROSOFT\SurfacePro9\qccdsp8280.mbn      CDSP / NSP0      (DT: &remoteproc_nsp0)
    firmware\qcom\sc8280xp\MICROSOFT\SurfacePro9\*.jsn               protection-domain maps, battmgr
    extras\<category>\...                                            everything else of interest, raw,
                                                                     for the next debugging round
                                                                     (Wi-Fi bdwlan.*, BT hpnv*/hpbtfw*,
                                                                     SLPI, audio, modem)
    manifest.csv                                                     source path, size, SHA256 of every file

  On the stick, Linux copies firmware\ into /lib/firmware/updates/ at every boot (see README.md).

.PARAMETER Destination
  Folder to write into. Default: the root of the volume labelled ARCATAFW.

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File E:\extract-firmware.ps1
  powershell -ExecutionPolicy Bypass -File .\extract-firmware.ps1 -Destination D:\arcata-fw
#>
[CmdletBinding()]
param(
    [string]$Destination
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$Repo = Join-Path $env:SystemRoot 'System32\DriverStore\FileRepository'
if (-not (Test-Path -LiteralPath $Repo)) { throw "DriverStore not found at $Repo" }

if (-not $Destination) {
    $vol = Get-Volume -ErrorAction SilentlyContinue | Where-Object { $_.FileSystemLabel -eq 'ARCATAFW' -and "$($_.DriveLetter)" -match '^[A-Za-z]$' }  # a volume without a letter has DriveLetter = [char]0, which is truthy
    if (-not $vol) {
        throw "No volume labelled ARCATAFW has a drive letter. Plug in the Arcata USB stick (and cancel any 'format disk' prompt), or pass -Destination <folder>."
    }
    if (@($vol).Count -gt 1) { throw "More than one ARCATAFW volume is mounted; pass -Destination explicitly." }
    $Destination = "$($vol.DriveLetter):\"
}

# Refuse to write anywhere under the Windows directory or Program Files: the script must not modify Windows.
$destFull = [System.IO.Path]::GetFullPath($Destination)
foreach ($forbidden in @($env:SystemRoot, $env:ProgramFiles, ${env:ProgramFiles(x86)}, $env:ProgramData)) {
    if ($forbidden -and $destFull.StartsWith([System.IO.Path]::GetFullPath($forbidden), [StringComparison]::OrdinalIgnoreCase)) {
        throw "Refusing to write into $forbidden. Choose the USB stick or a folder of your own."
    }
}

$FwDir = Join-Path $destFull 'firmware\qcom\sc8280xp\MICROSOFT\SurfacePro9'
$Extras = Join-Path $destFull 'extras'
New-Item -ItemType Directory -Force -Path $FwDir, $Extras | Out-Null

$manifest = New-Object System.Collections.Generic.List[object]

function Copy-Blob([System.IO.FileInfo]$src, [string]$dstDir, [string]$dstName) {
    if (-not $dstName) { $dstName = $src.Name }
    New-Item -ItemType Directory -Force -Path $dstDir | Out-Null
    $dst = Join-Path $dstDir $dstName
    Copy-Item -LiteralPath $src.FullName -Destination $dst -Force
    $manifest.Add([pscustomobject]@{
        Destination = $dst.Substring($destFull.Length).TrimStart('\')
        Source      = $src.FullName
        Size        = $src.Length
        SHA256      = (Get-FileHash -LiteralPath $dst -Algorithm SHA256).Hash
        SourceDate  = $src.LastWriteTime.ToString('yyyy-MM-dd')
    })
}

# Newest copy wins when several driver versions sit in the store.
function Find-Newest([string]$name) {
    Get-ChildItem -LiteralPath $Repo -Recurse -File -Filter $name -ErrorAction SilentlyContinue |
        Sort-Object LastWriteTime -Descending | Select-Object -First 1
}

Write-Host "Reading $Repo"
Write-Host "Writing $destFull"

# --- Required: the three files the Arcata device tree names -------------------------------------
$required = 'qcdxkmsuc8280.mbn', 'qcadsp8280.mbn', 'qccdsp8280.mbn'
$missing = @()
foreach ($n in $required) {
    $f = Find-Newest $n
    if ($f) { Copy-Blob $f $FwDir; Write-Host "  [ok]      $n  <-  $($f.Directory.Name)" }
    else    { $missing += $n;      Write-Warning "  [MISSING] $n" }
}

# --- Companions the X13s ships next to its DSP images (pd-mapper / battery manager maps) ---------
foreach ($n in 'adspr.jsn', 'adsps.jsn', 'adspua.jsn', 'battmgr.jsn', 'cdspr.jsn') {
    $f = Find-Newest $n
    if ($f) { Copy-Blob $f $FwDir; Write-Host "  [ok]      $n" }
}

# --- Video codec firmware (iris, enabled in the DT): optional, Surface-signed -----------------------------
$f = Find-Newest 'qcvss8280.mbn'
if ($f) { Copy-Blob $f $FwDir; Write-Host "  [ok]      qcvss8280.mbn (video decode)" }
else    { Write-Warning "  [missing] qcvss8280.mbn - no hardware video decode" }

# --- Extras: copied raw, not used by Linux as-is --------------------------------------------------
$extraSets = [ordered]@{
    'slpi'      = @('qcslpi8280.mbn', 'slpi*.jsn')
    'venus'     = @('qcvss8280.mbn')
    'wlan'      = @('bdwlan*', 'Data*.msc', 'wlanmdsp.mbn', 'amss*.bin', 'm3*.bin', 'regdb*.bin')
    'bluetooth' = @('hpbtfw*', 'hpnv*', 'hmtbtfw*', 'hmtnv*')
    'audio'     = @('*8280*.acdb', 'qcaudio*.bin', 'audioreach*')
    'modem'     = @('qcmpss8280*.mbn')
    # Camera: the Windows sensor register/tuning settings, to compare with Linux's ov13858 tables
    # (rear raw is ~50x too dark on Linux while Windows is bright).
    'camera'    = @('*ov13858*', '*ov5693*', '*13858*', '*vd55g*', 'com.qti.sensor*', 'com.qti.sensormodule*', 'com.qti.tuned*',
                    '*camxsensor*', 'com.surface.*', 'SCFG_*', 'CAM?_RES_*', 'CAMP_RES*', 'C?MD.bin', 'C?PF.bin', 'CIPF.bin',
                    'IRS?.bin', 'qccam*.inf', 'surfacecam*.inf')
}
foreach ($cat in $extraSets.Keys) {
    $seen = @{}
    foreach ($pat in $extraSets[$cat]) {
        Get-ChildItem -LiteralPath $Repo -Recurse -File -Filter $pat -ErrorAction SilentlyContinue |
            Sort-Object LastWriteTime -Descending | ForEach-Object {
                # keep each file name once (newest); keep the source package name in the path
                if (-not $seen.ContainsKey($_.Name)) {
                    $seen[$_.Name] = $true
                    Copy-Blob $_ (Join-Path $Extras "$cat\$($_.Directory.Name)") $null
                }
            }
    }
    Write-Host ("  [extras]  {0,-10} {1} file(s)" -f $cat, $seen.Count)
}

# --- Record what the machine is, for the build log ------------------------------------------------
$info = Join-Path $destFull 'machine-info.txt'
$cs = Get-CimInstance Win32_ComputerSystem
$bios = Get-CimInstance Win32_BIOS
@(
    "Extracted: $(Get-Date -Format s)"
    "Model:     $($cs.Manufacturer) $($cs.Model) / SKU $($cs.SystemSKUNumber)"
    "UEFI:      $($bios.SMBIOSBIOSVersion) ($($bios.ReleaseDate))"
    "Windows:   $((Get-CimInstance Win32_OperatingSystem).Caption) $((Get-CimInstance Win32_OperatingSystem).Version)"
    "Qualcomm driver packages present:"
) + (Get-ChildItem -LiteralPath $Repo -Directory | Where-Object Name -match '^(qc|qcom)' | ForEach-Object { "  $($_.Name)" }) |
    Set-Content -LiteralPath $info -Encoding UTF8

$manifest | Export-Csv -LiteralPath (Join-Path $destFull 'manifest.csv') -NoTypeInformation -Encoding UTF8

Write-Host ""
if ($missing.Count) {
    Write-Warning ("Missing required file(s): " + ($missing -join ', ') + ". Linux will boot, but without the GPU (zap) / audio+battery (ADSP) / compute (CDSP) for those. machine-info.txt (in the destination folder) lists the model, UEFI and Windows versions and the Qualcomm driver packages found: use it for your own debugging, or attach it to an issue if you want to report this.")
    exit 2
}
Write-Host "Done. $($manifest.Count) file(s) copied. Safely eject the stick before booting it."

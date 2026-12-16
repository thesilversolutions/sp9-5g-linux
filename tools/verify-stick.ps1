# Read-back check after flashing: compares the USB stick with the .img, 4 MiB at a time, and reports
# every differing range with the partition it falls in. Run it right after Rufus finishes, BEFORE
# extract-firmware.ps1 and before booting (both change the stick). Read-only: it writes nothing.
#
# Windows mounts the stick's FAT partition ARCATAFW as soon as the flash finishes and writes to it
# (e.g. "System Volume Information"), so a byte-exact match is not expected there. The verdict:
#   MATCH        every byte equals the image
#   OK           the only differences are inside ARCATAFW (Windows' own writes); ESP and root are exact
#   MISMATCH     a difference outside ARCATAFW: re-flash
#
# Usage (elevated PowerShell; raw disk reads need admin):
#   powershell -ExecutionPolicy Bypass -File verify-stick.ps1 -Image C:\path\arcata-ubuntu-...-build-NN.img
# Optional: -Disk <number> to pick the stick explicitly.
# Testing only: -Device <file> compares against a file, with ARCATAFW assumed at 8-12 MiB.
param(
	[Parameter(Mandatory = $true)][string]$Image,
	[int]$Disk = -1,
	[string]$Device = ''
)
$ErrorActionPreference = 'Stop'
$img = Get-Item -LiteralPath $Image
[long]$size = $img.Length
if ($size % 512 -ne 0) { throw "Image size $size is not a multiple of 512." }

if ($Device) {
	$parts = @([pscustomobject]@{ Num = 2; Name = 'ARCATAFW'; Start = [long]8MB; End = [long]12MB })
} else {
	$principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
	if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
		throw 'Run this from an elevated PowerShell (raw disk reads need admin).'
	}
	# The stick: a USB disk that is neither the boot nor the system disk and is at least the image size.
	$candidates = @(Get-Disk | Where-Object { $_.BusType -eq 'USB' -and -not $_.IsBoot -and -not $_.IsSystem -and $_.Size -ge $size })
	if ($Disk -ge 0) { $candidates = @($candidates | Where-Object Number -eq $Disk) }
	if ($candidates.Count -ne 1) {
		Get-Disk | Format-Table Number, FriendlyName, BusType, Size, IsBoot, IsSystem -AutoSize | Out-Host
		throw "Expected exactly one USB stick, found $($candidates.Count). Pass -Disk <number>."
	}
	$d = $candidates[0]
	Write-Host ("Stick: disk {0}, {1}, {2:N1} GB" -f $d.Number, $d.FriendlyName, ($d.Size / 1GB))
	$Device = '\\.\PhysicalDrive' + $d.Number
	# Partition ranges on the stick, to name where any difference is.
	$parts = @(Get-Partition -DiskNumber $d.Number | ForEach-Object {
		$name = switch ($_.PartitionNumber) { 1 { 'ESP' } 2 { 'ARCATAFW' } 3 { 'root' } default { "p$($_.PartitionNumber)" } }
		[pscustomobject]@{ Num = $_.PartitionNumber; Name = $name; Start = [long]$_.Offset; End = [long]$_.Offset + [long]$_.Size }
	})
}
function Get-Where([long]$o) {
	foreach ($p in $parts) { if ($o -ge $p.Start -and $o -lt $p.End) { return "p$($p.Num) $($p.Name)" } }
	return 'outside partitions (GPT)'
}

Write-Host "Comparing $([math]::Round($size / 1GB, 2)) GB, image vs stick..."
$chunk = 4MB
$a = New-Object byte[] $chunk; $b = New-Object byte[] $chunk
$diffs = New-Object 'System.Collections.Generic.List[long]'
$badChunks = 0
# Byte comparison in compiled C# (Windows' built-in compiler; nothing is installed). PowerShell loops
# over sectors made a run with many differing chunks crawl.
if (-not ('ArcataCmp' -as [type])) {
	Add-Type -TypeDefinition @'
public static class ArcataCmp {
	public static bool Same(byte[] a, byte[] b, int len) {
		for (int i = 0; i < len; i++) if (a[i] != b[i]) return false;
		return true;
	}
	// start offsets (within the chunk) of the 512-byte sectors that differ
	public static int[] DiffSectors(byte[] a, byte[] b, int len) {
		var l = new System.Collections.Generic.List<int>();
		for (int s = 0; s < len; s += 512)
			for (int i = s; i < s + 512 && i < len; i++)
				if (a[i] != b[i]) { l.Add(s); break; }
		return l.ToArray();
	}
}
'@
}
$fi = [IO.File]::OpenRead($img.FullName)
$fs = New-Object IO.FileStream($Device, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
$clock = [Diagnostics.Stopwatch]::StartNew(); $stickTime = New-Object Diagnostics.Stopwatch
try {
	[long]$off = 0
	while ($off -lt $size) {
		$want = [int][math]::Min([long]$chunk, [long]($size - $off))	# Int64: the image is > 2 GB
		$na = 0; while ($na -lt $want) { $r = $fi.Read($a, $na, $want - $na); if ($r -le 0) { throw 'image ended early' }; $na += $r }
		$stickTime.Start()
		$nb = 0; while ($nb -lt $want) { $r = $fs.Read($b, $nb, $want - $nb); if ($r -le 0) { throw "stick ended early at byte $off" }; $nb += $r }
		$stickTime.Stop()
		if ($off -eq 0) {	# keep both primary GPT headers (LBA 1) for the check below
			$hdrImg = New-Object byte[] 512; [Array]::Copy($a, 512, $hdrImg, 0, 512)
			$hdrStick = New-Object byte[] 512; [Array]::Copy($b, 512, $hdrStick, 0, 512)
		}
		if (-not [ArcataCmp]::Same($a, $b, $want)) {
			$badChunks++
			if ($badChunks -gt 64) {	# too many to detail: record the whole chunk
				for ($i = 0; $i -lt $want; $i += 512) { $diffs.Add($off + $i) }
			} else {
				foreach ($i in [ArcataCmp]::DiffSectors($a, $b, $want)) { $diffs.Add($off + $i) }
			}
		}
		$off += $want
		if (($off % 512MB) -eq 0) {
			Write-Host ("  {0,6:N0} MB  stick reads {1,5:N1} MB/s  overall {2,5:N1} MB/s  differing chunks so far: {3}" -f `
				($off / 1MB), ($off / 1MB / [math]::Max($stickTime.Elapsed.TotalSeconds, 0.001)),
				($off / 1MB / [math]::Max($clock.Elapsed.TotalSeconds, 0.001)), $badChunks)
		}
	}
} finally { $fi.Dispose(); $fs.Dispose() }
Write-Host ("Read {0:N0} MB in {1:N0} s." -f ($size / 1MB), $clock.Elapsed.TotalSeconds)

if ($diffs.Count -eq 0) { Write-Host 'MATCH: the stick holds exactly the image.' -ForegroundColor Green; exit 0 }

# Group the differing sectors into contiguous ranges and name their partitions.
$ranges = New-Object 'System.Collections.Generic.List[object]'
[long]$rs = $diffs[0]; [long]$re = $diffs[0]
for ($k = 1; $k -lt $diffs.Count; $k++) {
	if ($diffs[$k] -eq $re + 512) { $re = $diffs[$k] } else { $ranges.Add(@($rs, $re)); $rs = $diffs[$k]; $re = $diffs[$k] }
}
$ranges.Add(@($rs, $re))
# The image is smaller than the stick, so its GPT header puts the backup GPT at the image's end. Windows
# rewrites the primary header to point at the stick's real end (and writes the backup there). That is
# fine if ONLY AlternateLBA (32), LastUsableLBA (48) and HeaderCRC32 (16) changed.
$gptMoved = $false
if ($diffs.Contains([long]512)) {
	$same = $true
	for ($j = 0; $j -lt 92; $j++) {
		if (($j -ge 16 -and $j -lt 20) -or ($j -ge 32 -and $j -lt 40) -or ($j -ge 48 -and $j -lt 56)) { continue }
		if ($hdrImg[$j] -ne $hdrStick[$j]) { $same = $false; break }
	}
	$sig = [Text.Encoding]::ASCII.GetString($hdrStick, 0, 8)
	if ($same -and $sig -eq 'EFI PART') {
		$gptMoved = $true
		Write-Host ("GPT header (LBA 1): backup GPT moved from LBA {0:N0} (end of image) to LBA {1:N0} (end of stick); partitions unchanged." -f `
			[BitConverter]::ToUInt64($hdrImg, 32), [BitConverter]::ToUInt64($hdrStick, 32))
	} else {
		Write-Host 'GPT header (LBA 1) differs in more than the backup location.' -ForegroundColor Red
	}
}
$outside = 0
Write-Host "$($diffs.Count) differing sectors in $($ranges.Count) range(s):"
for ($k = 0; $k -lt $ranges.Count; $k++) {
	$r = $ranges[$k]; $where = Get-Where $r[0]
	if ($gptMoved -and $r[0] -eq 512 -and $r[1] -eq 512) { $where = 'GPT header: backup location only (OK)' }
	elseif ($where -notlike '*ARCATAFW*') { $outside++ }
	if ($k -lt 40) { Write-Host ("  bytes {0,14:N0} .. {1,14:N0}  ({2:N0} sectors)  {3}" -f $r[0], ($r[1] + 511), (($r[1] + 512 - $r[0]) / 512), $where) }
}
if ($ranges.Count -gt 40) { Write-Host "  ... $($ranges.Count - 40) more range(s)" }
if ($outside -eq 0) {
	Write-Host 'OK: only Windows'' own changes differ (ARCATAFW, GPT backup location). ESP, partition table and root are exact.' -ForegroundColor Green
	exit 0
}
Write-Host "MISMATCH: $outside range(s) outside ARCATAFW differ. Re-flash the stick (or try another one) before booting it." -ForegroundColor Red
exit 1

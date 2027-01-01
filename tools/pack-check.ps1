<#
Packs a script into the text blindspot-fleet.ps1 carries as $PackedCheck, or unpacks a built
blindspot-fleet.ps1 to read what is inside. Unpacking runs nothing from that file.

  pwsh -NoProfile -File tools/pack-check.ps1 <script> <text file>
  pwsh -NoProfile -File tools/pack-check.ps1 -Unpack blindspot-fleet.ps1 [<script>]

-Unpack prints the SHA-256 of the script inside, and with a second path writes it there. The text is
plain ASCII, smaller than gzip and base64 would make it. Unpack-Check, below, says what its four steps
are. Packing fails, and writes nothing, unless Unpack-Check gives back every byte.
#>
param([Parameter(Mandatory = $true, Position = 0)][string]$In, [Parameter(Position = 1)][string]$Out = '', [switch]$Unpack)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2
function Fail([string]$m) { [Console]::Error.WriteLine("pack-check: $m"); exit 1 }
# >>> unpack: copied from gird-fleet.ps1 by tools/gen.sh. Edit it there, then run it.
# The check's bytes from the text tools/pack-check.ps1 makes of it, whose steps this undoes in reverse:
# 1. base91, two characters for 13 or 14 bits: # to }, with ~ for the quote that would end the string;
# 2. deflate;
# 3. bytes 128 to 255, each standing for the pair at its place in the first 256 characters;
# 4. one line, parts split by byte 1, for table rows that differ only in their second word.
# A damaged text throws or gives other bytes: the caller compares the SHA-256 before it uses them.
function Unpack-Check([string]$text) {
  $b = [Text.Encoding]::ASCII.GetBytes($text.Replace('~', "'"))
  $z = New-Object byte[] ($b.Length + 2); $n = 0; $acc = 0; $bits = 0
  for ($i = 0; $i + 1 -lt $b.Length; $i += 2) {
    $v = $b[$i] - 35 + 91 * ($b[$i + 1] - 35)
    $acc = $acc -bor ($v -shl $bits)
    if (($v -band 8191) -gt 88) { $bits += 13 } else { $bits += 14 }
    while ($bits -ge 8) { $z[$n] = $acc -band 255; $n++; $acc = $acc -shr 8; $bits -= 8 }
  }
  $ms = New-Object IO.MemoryStream ($z, 0, $n)
  $df = New-Object IO.Compression.DeflateStream ($ms, [IO.Compression.CompressionMode]::Decompress)
  $out = New-Object IO.MemoryStream
  $df.CopyTo($out); $df.Dispose(); $ms.Dispose()
  $t = [Text.Encoding]::GetEncoding(28591).GetString($out.ToArray()); $out.Dispose()
  $pairs = $t.Substring(0, 256); $t = $t.Substring(256)
  for ($i = 127; $i -ge 0; $i--) { $t = $t.Replace([string][char](128 + $i), $pairs.Substring(2 * $i, 2)) }
  $lines = foreach ($l in $t.Split([char]10)) {
    $f = $l.Split([char]1)
    if ($f.Length -lt 3) { $l } else { for ($i = 1; $i -lt $f.Length - 1; $i++) { $f[0] + ' ' + $f[$i] + ' ' + $f[$f.Length - 1] } }
  }
  , [Text.Encoding]::ASCII.GetBytes($lines -join "`n")
}
# <<< unpack
function Write-Out([byte[]]$b) { [IO.File]::WriteAllBytes($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Out), $b) }

# How often each pair of bytes comes up, at 256 * the first + the second.
function Count-Pairs([byte[]]$b) {
  $c = New-Object int[] 65536
  $p = [int]$b[0]
  for ($i = 1; $i -lt $b.Length; $i++) { $q = [int]$b[$i]; $c[256 * $p + $q]++; $p = $q }
  , $c
}
function Group-Rows([string]$t) {
  $l = New-Object System.Collections.Generic.List[string]
  $head = $null; $tail = $null; $mid = New-Object System.Collections.Generic.List[string]
  foreach ($x in ($t.Split([char]10) + @($null))) {
    $m = $null; if ($null -ne $x) { $m = [regex]::Match($x, '\A([^ ]+) ([^ ]+) (.+)\z') }
    if ($null -ne $m -and $m.Success -and $m.Groups[1].Value -ceq $head -and $m.Groups[3].Value -ceq $tail) { $mid.Add($m.Groups[2].Value); continue }
    if ($mid.Count -eq 1) { $l.Add("$head $($mid[0]) $tail") } elseif ($mid.Count) { $l.Add($head + [char]1 + ($mid -join [string][char]1) + [char]1 + $tail) }
    $mid.Clear(); $head = $null
    if ($null -ne $m -and $m.Success) { $head = $m.Groups[1].Value; $tail = $m.Groups[3].Value; $mid.Add($m.Groups[2].Value) } elseif ($null -ne $x) { $l.Add($x) }
  }
  $l -join "`n"
}
# The commonest pairs first, eight at a time so that the counting, the slow part, runs 16 times and
# not 128. Two pairs of one round never share a byte: taking one would make the other's count wrong.
function Pair-Bytes([string]$t) {
  $latin = [Text.Encoding]::GetEncoding(28591)
  $pairs = ''; $code = 128
  while ($code -lt 256) {
    $c = Count-Pairs $latin.GetBytes($t)
    $keys = New-Object long[] 65536
    for ($i = 0; $i -lt 65536; $i++) { $keys[$i] = - (65536 * [long]$c[$i] + 65535 - $i) }
    [Array]::Sort($keys)
    $used = @{}; $took = 0
    foreach ($k in $keys) {
      if ($took -eq 8) { break }
      $i = 65535 - (-$k % 65536); $x = $i -shr 8; $y = $i -band 255
      if ($used[$x] -or $used[$y]) { continue }
      $used[$x] = $true; $used[$y] = $true
      $p = [string][char]$x + [char]$y
      $t = $t.Replace($p, [string][char]$code); $pairs += $p; $code++; $took++
    }
  }
  $pairs + $t
}
function To-Base91([byte[]]$b) {
  $sb = New-Object Text.StringBuilder
  $acc = 0; $bits = 0
  for ($i = 0; $i -lt $b.Length -or $bits -gt 0; $i++) {
    if ($i -lt $b.Length) { $acc = $acc -bor ([int]$b[$i] -shl $bits); $bits += 8; if ($bits -lt 14) { continue } }
    $v = $acc -band 8191; $w = 13
    if ($v -le 88) { $v = $acc -band 16383; $w = 14 }
    $acc = $acc -shr $w; $bits -= $w
    [void]$sb.Append([char](35 + $v % 91)).Append([char](35 + ($v - $v % 91) / 91))
  }
  $sb.ToString().Replace("'", '~')
}
function Pack([byte[]]$b) {
  $ms = New-Object IO.MemoryStream
  $df = New-Object IO.Compression.DeflateStream ($ms, [IO.Compression.CompressionLevel]::SmallestSize)
  $x = [Text.Encoding]::GetEncoding(28591).GetBytes((Pair-Bytes (Group-Rows ([Text.Encoding]::ASCII.GetString($b)))))
  $df.Write($x, 0, $x.Length); $df.Dispose()
  To-Base91 $ms.ToArray()
}

$bytes = [IO.File]::ReadAllBytes((Resolve-Path -LiteralPath $In).ProviderPath)
if (-not $Unpack) {
  if (-not $Out) { Fail 'name the file to write the text to' }
  foreach ($x in $bytes) { if ($x -gt 127 -or $x -eq 1) { Fail "$In is not plain ASCII, or holds byte 1" } }
  $text = Pack $bytes
  if ([Convert]::ToBase64String((Unpack-Check $text)) -cne [Convert]::ToBase64String($bytes)) { Fail "$In does not come back the same when unpacked" }
  Write-Out ([Text.Encoding]::ASCII.GetBytes($text))
  exit 0
}
$m = [regex]::Matches([Text.Encoding]::GetEncoding(28591).GetString($bytes), "(?m)^\`$PackedCheck = '([#-&(-~]+)'`$")
if ($m.Count -ne 1) { Fail "$In has no `$PackedCheck line, or more than one" }
try { $got = Unpack-Check $m[0].Groups[1].Value } catch { Fail "$In holds a packed check that does not unpack" }
if ($Out) { Write-Out $got }
$sha = [Security.Cryptography.SHA256]::Create()
try { [Console]::Out.WriteLine((-join ($sha.ComputeHash($got) | ForEach-Object { $_.ToString('x2') }))) } finally { $sha.Dispose() }

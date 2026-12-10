#Requires -Version 5.1
<# Independent host-side verification; reads evidence only and writes no files. #>
[CmdletBinding()]
param([Parameter(Mandatory=$true)][string]$Root)
$ErrorActionPreference='Stop'
Purpose: add the Win32 extended-length prefix so Windows PowerShell 5.1 can open paths of 260+ characters.
Input: full local or UNC path. Output: \?\ or \?\UNC\ prefixed path on Windows; unchanged elsewhere. Kept local: the verifier does not load collector libraries.
function ConvertTo-VerifyLongPath {
    param([Parameter(Mandatory=$true)][string]$Path)
    if ([IO.Path]::DirectorySeparatorChar -ne '') {return $Path}
    if ($Path.StartsWith('\?')) {return $Path}
    if ($Path.StartsWith('\')) {return '\?\UNC'+$Path.Substring(2)}
    return '\?'+$Path
}
Purpose: SHA-256 of a file opened read-only through the long-path prefix. Input: prefixed path. Output: {Length; Hash}.
function Get-VerifyFileDigest {
    param([Parameter(Mandatory=$true)][string]$Path)
    $stream=$null;$algorithm=$null
    try {
        $stream=New-Object IO.FileStream ($Path,[IO.FileMode]::Open,[IO.FileAccess]::Read,[IO.FileShare]::Read)
        $algorithm=[Security.Cryptography.SHA256]::Create()
        $length=$stream.Length
        $hash=([BitConverter]::ToString($algorithm.ComputeHash($stream))).Replace('-','')
        return [pscustomobject]@{Length=$length;Hash=$hash}
    } finally {if ($stream) {$stream.Dispose()};if ($algorithm) {$algorithm.Dispose()}}
}
$rootPath=[IO.Path]::GetFullPath($Root).TrimEnd('','/')
$longRoot=ConvertTo-VerifyLongPath $rootPath
$manifest=Join-Path $rootPath '80_report\evidencehashes.csv'
$rows=@(Import-Csv -LiteralPath $manifest)
if (-not $rows.Count) {throw 'Manifest is empty.'}
$seen=@{};$errors=New-Object System.Collections.Generic.List[string]
foreach ($row in $rows) {
    $relative=[string]$row.OutputFile
    if ([IO.Path]::IsPathRooted($relative) -or $relative -match ':' -or @($relative -split '[\/]') -contains '..') {throw ('Unsafe manifest path: '+$relative)}
    # GetFullPath rejects 260+ character paths on Windows PowerShell 5.1, so normalize the already-validated relative path by hand.
    $segments=@($relative -split '[\/]')
    if (@($segments | Where-Object {$ -eq '' -or $ -eq '.'}).Count) {throw ('Unsafe manifest path: '+$relative)}
    $relative=$segments -join ''
    $full=$rootPath+[IO.Path]::DirectorySeparatorChar+($segments -join [IO.Path]::DirectorySeparatorChar)
    if ($full -eq $manifest) {throw 'Manifest path leaves evidence root or hashes itself.'}
    if ($seen.ContainsKey($relative)) {throw ('Duplicate manifest entry: '+$relative)}
    $seen[$relative]=$true
    try {
        if ($row.Status -ne 'SUCCESS' -or $row.SHA256 -notmatch '^[0-9A-Fa-f]{64}$') {throw 'Hash status is not SUCCESS or SHA256 is invalid.'}
        $longFull=ConvertTo-VerifyLongPath $full
        if (-not [IO.File]::Exists($longFull)) {throw ('File not found: '+$full)}
        $digest=Get-VerifyFileDigest $longFull
        if ($digest.Length -ne [long]$row.SizeBytes) {throw 'Size mismatch.'}
        if ($digest.Hash -ine $row.SHA256) {throw 'SHA256 mismatch.'}
    } catch {$errors.Add($relative+': '+$.Exception.Message)}
}
Detect added files, not only modified/missing files in the manifest.
Walk with the prefixed root so deep directories stay reachable; relative names are taken after the prefixed root.
$longManifest=ConvertTo-VerifyLongPath $manifest
$stack=New-Object System.Collections.Generic.Stack[string];$stack.Push($longRoot)
while ($stack.Count) {
    foreach ($item in (New-Object IO.DirectoryInfo ($stack.Pop())).GetFileSystemInfos()) {
        if (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {throw 'Reparse point in evidence output.'}
        if ($item -is [IO.DirectoryInfo]) {$stack.Push($item.FullName);continue}
        if ($item.FullName -eq $longManifest) {continue}
        $relative=$item.FullName.Substring($longRoot.Length+1).Replace('/','')
        if (-not $seen.ContainsKey($relative)) {$errors.Add('Unlisted file: '+$relative)}
    }
}
if ($errors.Count) {throw ($errors.ToArray() -join "`n")}
"PASS: $($rows.Count) evidence files match SHA-256 and sizes; no unlisted files. Preserve a separate trusted copy/hash of the manifest."
@echo off
setlocal EnableExtensions DisableDelayedExpansion
chcp 65001 >nul

set "ZF_BATCH_FILE=%~f0"
set "ZF_ARG1=%~1"
set "ZF_ARG2=%~2"
set "ZF_ARG3=%~3"
set "ZF_ARG4=%~4"

if not "%~5"=="" (
  echo ERROR: Too many arguments. Run this tool with /HELP to see the supported syntax.
  exit /b 1
)

powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -Command ^
  "$ErrorActionPreference = 'Stop'; $raw = [IO.File]::ReadAllText($env:ZF_BATCH_FILE); $marker = ':__POWERSHELL_PAYLOAD_BELOW__'; $index = $raw.LastIndexOf($marker, [StringComparison]::Ordinal); if ($index -lt 0) { throw 'Embedded PowerShell payload marker not found.' }; $payload = $raw.Substring($index + $marker.Length); & ([ScriptBlock]::Create($payload))"

set "ZF_EXIT_CODE=%ERRORLEVEL%"
echo.
if "%ZF_EXIT_CODE%"=="0" (
  echo Zero-Friction Obsidian Organizer finished successfully.
) else (
  echo Zero-Friction Obsidian Organizer stopped with exit code %ZF_EXIT_CODE%.
)
if /I not "%ZF_ARG1%"=="/YES" if /I not "%ZF_ARG2%"=="/YES" if /I not "%ZF_ARG3%"=="/YES" if /I not "%ZF_ARG4%"=="/YES" pause
exit /b %ZF_EXIT_CODE%

:__POWERSHELL_PAYLOAD_BELOW__

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$script:ToolName = 'Zero-Friction Obsidian Organizer'
$script:ToolVersion = '1.0.0'
$script:MutationStarted = $false
$script:BackupPath = $null
$script:VaultPath = $null
$script:SourceManifest = $null
$script:LogLines = New-Object System.Collections.Generic.List[string]
$script:TestFailureStage = $env:ZF_TEST_FAIL_STAGE

function Write-ZfLine {
    param([string]$Message = '')
    Write-Host $Message
    $script:LogLines.Add($Message)
}

function Write-ZfStep {
    param([int]$Number, [int]$Total, [string]$Message)
    Write-ZfLine (('[{0}/{1}] {2}' -f $Number, $Total, $Message))
}

function Stop-Zf {
    param([string]$Message)
    throw $Message
}

function Get-FullPathSafe {
    param([string]$Path)
    return [IO.Path]::GetFullPath($Path)
}

function Get-RelativePathZf {
    param([string]$Root, [string]$Path)
    $rootFull = (Get-FullPathSafe $Root).TrimEnd('\')
    $pathFull = Get-FullPathSafe $Path
    if ($pathFull.Equals($rootFull, [StringComparison]::OrdinalIgnoreCase)) { return '' }
    if (-not $pathFull.StartsWith($rootFull + '\', [StringComparison]::OrdinalIgnoreCase)) {
        Stop-Zf "Path is outside the validated vault: $pathFull"
    }
    return $pathFull.Substring($rootFull.Length + 1).Replace('\', '/')
}

function Join-VaultPath {
    param([string]$RelativePath)
    $candidate = Get-FullPathSafe (Join-Path $script:VaultPath ($RelativePath.Replace('/', '\')))
    $vaultFull = (Get-FullPathSafe $script:VaultPath).TrimEnd('\')
    if (-not $candidate.StartsWith($vaultFull + '\', [StringComparison]::OrdinalIgnoreCase)) {
        Stop-Zf "Refusing to use a path outside the vault: $candidate"
    }
    return $candidate
}

function Write-Utf8NoBom {
    param([string]$Path, [string]$Text)
    $encoding = New-Object Text.UTF8Encoding($false)
    [IO.File]::WriteAllText($Path, $Text, $encoding)
}

function Get-Sha256ForBytes {
    param([byte[]]$Bytes)
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        return ([BitConverter]::ToString($sha.ComputeHash($Bytes))).Replace('-', '')
    }
    finally {
        $sha.Dispose()
    }
}

function Get-Sha256ForFile {
    param([string]$Path)
    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash
}

function Read-Utf8TextFile {
    param([string]$Path)
    $bytes = [IO.File]::ReadAllBytes($Path)
    $hasBom = $bytes.Length -ge 3 -and $bytes[0] -eq 239 -and $bytes[1] -eq 187 -and $bytes[2] -eq 191
    $offset = if ($hasBom) { 3 } else { 0 }
    $length = $bytes.Length - $offset
    $strictUtf8 = New-Object Text.UTF8Encoding($false, $true)
    try {
        $text = $strictUtf8.GetString($bytes, $offset, $length)
    }
    catch {
        Stop-Zf "Markdown file is not valid UTF-8 and cannot be safely rewritten: $Path"
    }
    return [pscustomobject]@{ Text = $text; HasBom = $hasBom }
}

function Get-Utf8Bytes {
    param([string]$Text, [bool]$HasBom)
    $encoding = New-Object Text.UTF8Encoding($HasBom)
    $body = $encoding.GetBytes($Text)
    if (-not $HasBom) { return $body }
    $preamble = $encoding.GetPreamble()
    $combined = New-Object byte[] ($preamble.Length + $body.Length)
    [Array]::Copy($preamble, 0, $combined, 0, $preamble.Length)
    [Array]::Copy($body, 0, $combined, $preamble.Length, $body.Length)
    return $combined
}

function Write-Utf8PreservingBom {
    param([string]$Path, [string]$Text, [bool]$HasBom)
    $encoding = New-Object Text.UTF8Encoding($HasBom)
    [IO.File]::WriteAllText($Path, $Text, $encoding)
}

function Get-TreeManifest {
    param([string]$Root)
    $rootFull = (Get-FullPathSafe $Root).TrimEnd('\')
    $files = @{}
    $directories = New-Object System.Collections.Generic.List[string]
    foreach ($directory in @(Get-ChildItem -LiteralPath $rootFull -Force -Recurse -Directory -ErrorAction Stop)) {
        $relative = Get-RelativePathZf -Root $rootFull -Path $directory.FullName
        $directories.Add($relative)
    }
    foreach ($file in @(Get-ChildItem -LiteralPath $rootFull -Force -Recurse -File -ErrorAction Stop)) {
        $relative = Get-RelativePathZf -Root $rootFull -Path $file.FullName
        $files[$relative] = [pscustomobject]@{
            Length = [int64]$file.Length
            Hash = Get-Sha256ForFile $file.FullName
        }
    }
    return [pscustomobject]@{
        Files = $files
        Directories = @($directories | Sort-Object -Unique)
    }
}

function Compare-TreeManifests {
    param($Expected, $Actual)
    $missingFiles = New-Object System.Collections.Generic.List[string]
    $extraFiles = New-Object System.Collections.Generic.List[string]
    $changedFiles = New-Object System.Collections.Generic.List[string]
    foreach ($path in $Expected.Files.Keys) {
        if (-not $Actual.Files.ContainsKey($path)) {
            $missingFiles.Add($path)
        }
        elseif ($Expected.Files[$path].Length -ne $Actual.Files[$path].Length -or $Expected.Files[$path].Hash -ne $Actual.Files[$path].Hash) {
            $changedFiles.Add($path)
        }
    }
    foreach ($path in $Actual.Files.Keys) {
        if (-not $Expected.Files.ContainsKey($path)) { $extraFiles.Add($path) }
    }
    $expectedDirs = @{}; foreach ($path in $Expected.Directories) { $expectedDirs[$path] = $true }
    $actualDirs = @{}; foreach ($path in $Actual.Directories) { $actualDirs[$path] = $true }
    $missingDirs = @($Expected.Directories | Where-Object { -not $actualDirs.ContainsKey($_) })
    $extraDirs = @($Actual.Directories | Where-Object { -not $expectedDirs.ContainsKey($_) })
    return [pscustomobject]@{
        IsEqual = $missingFiles.Count -eq 0 -and $extraFiles.Count -eq 0 -and $changedFiles.Count -eq 0 -and $missingDirs.Count -eq 0 -and $extraDirs.Count -eq 0
        MissingFiles = @($missingFiles)
        ExtraFiles = @($extraFiles)
        ChangedFiles = @($changedFiles)
        MissingDirectories = @($missingDirs)
        ExtraDirectories = @($extraDirs)
    }
}

function Normalize-VaultRelativePath {
    param([string]$Path)
    $parts = New-Object System.Collections.Generic.List[string]
    foreach ($part in $Path.Replace('\', '/').Split('/')) {
        if ([string]::IsNullOrWhiteSpace($part) -or $part -eq '.') { continue }
        if ($part -eq '..') {
            if ($parts.Count -eq 0) { return $null }
            $parts.RemoveAt($parts.Count - 1)
        }
        else {
            $parts.Add($part)
        }
    }
    return ($parts -join '/')
}

function Get-PosixDirectoryName {
    param([string]$Path)
    $normalized = $Path.Replace('\', '/')
    $index = $normalized.LastIndexOf('/')
    if ($index -lt 0) { return '' }
    return $normalized.Substring(0, $index)
}

function Get-RelativePosixPath {
    param([string]$FromDirectory, [string]$ToPath)
    $fromParts = @($FromDirectory.Replace('\', '/').Split('/') | Where-Object { $_ -ne '' })
    $toParts = @($ToPath.Replace('\', '/').Split('/') | Where-Object { $_ -ne '' })
    $common = 0
    while ($common -lt $fromParts.Count -and $common -lt $toParts.Count -and $fromParts[$common].Equals($toParts[$common], [StringComparison]::OrdinalIgnoreCase)) {
        $common++
    }
    $result = New-Object System.Collections.Generic.List[string]
    for ($i = $common; $i -lt $fromParts.Count; $i++) { $result.Add('..') }
    for ($i = $common; $i -lt $toParts.Count; $i++) { $result.Add($toParts[$i]) }
    if ($result.Count -eq 0) { return './' }
    return ($result -join '/')
}

function Get-AllJsonStrings {
    param($Value)
    $results = New-Object System.Collections.Generic.List[string]
    $stack = New-Object System.Collections.Stack
    if ($null -ne $Value) { $stack.Push($Value) }
    while ($stack.Count -gt 0) {
        $item = $stack.Pop()
        if ($null -eq $item) { continue }
        if ($item -is [string]) {
            $results.Add([string]$item)
        }
        elseif ($item -is [Collections.IDictionary]) {
            foreach ($key in $item.Keys) { $stack.Push($item[$key]) }
        }
        elseif ($item -is [pscustomobject]) {
            foreach ($property in $item.PSObject.Properties) { $stack.Push($property.Value) }
        }
        elseif ($item -is [Collections.IEnumerable]) {
            foreach ($child in $item) { $stack.Push($child) }
        }
    }
    return $results.ToArray()
}

function Test-StringMentionsTopFolder {
    param([string]$Value, [string]$FolderName)
    if ([string]::IsNullOrEmpty($Value)) { return $false }
    foreach ($segment in $Value.Replace('\', '/').Split('/')) {
        if ($segment.Equals($FolderName, [StringComparison]::OrdinalIgnoreCase)) { return $true }
    }
    return $false
}

function Get-UniqueGeneratedPath {
    param([string]$DirectoryRelative, [string]$BaseName, [string]$Extension)
    $counter = 1
    while ($true) {
        $name = if ($counter -eq 1) { "$BaseName$Extension" } else { "$BaseName $counter$Extension" }
        $relative = if ([string]::IsNullOrEmpty($DirectoryRelative)) { $name } else { "$DirectoryRelative/$name" }
        if (-not (Test-Path -LiteralPath (Join-VaultPath $relative))) { return $relative }
        $counter++
    }
}

function Get-UniqueSiblingDirectoryPath {
    param([string]$Parent, [string]$BaseName)
    $candidate = Join-Path $Parent $BaseName
    if (-not (Test-Path -LiteralPath $candidate)) { return $candidate }
    $counter = 2
    while ($true) {
        $candidate = Join-Path $Parent ($BaseName + '.' + $counter)
        if (-not (Test-Path -LiteralPath $candidate)) { return $candidate }
        $counter++
    }
}

function Get-MappedPath {
    param([string]$RelativePath, $DirectoryMoves, $FileMoves)
    $path = $RelativePath.Replace('\', '/').TrimStart('/')
    if ($FileMoves.ContainsKey($path)) { return [string]$FileMoves[$path] }
    foreach ($move in @($DirectoryMoves | Sort-Object { $_.Source.Length } -Descending)) {
        if ($path.Equals($move.Source, [StringComparison]::OrdinalIgnoreCase)) { return $move.Destination }
        if ($path.StartsWith($move.Source + '/', [StringComparison]::OrdinalIgnoreCase)) {
            return $move.Destination + $path.Substring($move.Source.Length)
        }
    }
    return $path
}

function New-FileIndex {
    param([string[]]$Paths)
    $exact = @{}
    $leaf = @{}
    $stem = @{}
    foreach ($originalPath in $Paths) {
        $path = $originalPath.Replace('\', '/').TrimStart('/')
        $exact[$path] = $path
        $leafName = [IO.Path]::GetFileName($path)
        $stemName = [IO.Path]::GetFileNameWithoutExtension($leafName)
        if (-not $leaf.ContainsKey($leafName)) { $leaf[$leafName] = New-Object System.Collections.Generic.List[string] }
        if (-not $stem.ContainsKey($stemName)) { $stem[$stemName] = New-Object System.Collections.Generic.List[string] }
        $leaf[$leafName].Add($path)
        $stem[$stemName].Add($path)
    }
    return [pscustomobject]@{ Exact = $exact; Leaf = $leaf; Stem = $stem }
}

function Resolve-WikiTarget {
    param([string]$SourcePath, [string]$Target, $Index)
    $candidate = $Target.Trim().Replace('\', '/').TrimStart('/')
    try { $candidate = [Uri]::UnescapeDataString($candidate) } catch {}
    $matches = New-Object System.Collections.Generic.List[string]
    if ($candidate.Contains('/')) {
        $checks = New-Object System.Collections.Generic.List[string]
        $checks.Add($candidate)
        if ([string]::IsNullOrEmpty([IO.Path]::GetExtension($candidate))) { $checks.Add($candidate + '.md') }
        $sourceDirectory = Get-PosixDirectoryName $SourcePath
        $relativeInput = $candidate
        if ($sourceDirectory) { $relativeInput = "$sourceDirectory/$candidate" }
        $relativeCandidate = Normalize-VaultRelativePath $relativeInput
        if ($null -ne $relativeCandidate) {
            $checks.Add($relativeCandidate)
            if ([string]::IsNullOrEmpty([IO.Path]::GetExtension($relativeCandidate))) { $checks.Add($relativeCandidate + '.md') }
        }
        foreach ($check in @($checks | Select-Object -Unique)) {
            if ($Index.Exact.ContainsKey($check)) { $matches.Add($Index.Exact[$check]) }
        }
    }
    else {
        if ($Index.Leaf.ContainsKey($candidate)) { foreach ($path in $Index.Leaf[$candidate]) { $matches.Add($path) } }
        if ([string]::IsNullOrEmpty([IO.Path]::GetExtension($candidate)) -and $Index.Stem.ContainsKey($candidate)) {
            foreach ($path in $Index.Stem[$candidate]) { $matches.Add($path) }
        }
    }
    $unique = @($matches | Sort-Object -Unique)
    return [pscustomobject]@{ Count = $unique.Count; Path = if ($unique.Count -eq 1) { $unique[0] } else { $null } }
}

function Split-MarkdownDestination {
    param([string]$Destination)
    $raw = $Destination.Trim()
    $wrapped = $raw.StartsWith('<') -and $raw.EndsWith('>')
    if ($wrapped) { $raw = $raw.Substring(1, $raw.Length - 2) }
    $suffix = ''
    $suffixIndexes = @(@($raw.IndexOf('#'), $raw.IndexOf('?')) | Where-Object { $_ -ge 0 })
    if ($suffixIndexes.Count -gt 0) {
        $suffixIndex = ($suffixIndexes | Measure-Object -Minimum).Minimum
        $suffix = $raw.Substring($suffixIndex)
        $raw = $raw.Substring(0, $suffixIndex)
    }
    return [pscustomobject]@{ Path = $raw; Suffix = $suffix; Wrapped = $wrapped }
}

function Test-ExternalDestination {
    param([string]$DestinationPath)
    if ([string]::IsNullOrWhiteSpace($DestinationPath)) { return $true }
    if ($DestinationPath.StartsWith('#')) { return $true }
    if ($DestinationPath.StartsWith('//') -or $DestinationPath.StartsWith('\\')) { return $true }
    return $DestinationPath -match '^[A-Za-z][A-Za-z0-9+.-]*:'
}

function Test-IndexInRanges {
    param([int]$Index, [object[]]$Ranges)
    foreach ($range in $Ranges) {
        if ($Index -ge $range.Start -and $Index -lt $range.End) { return $true }
    }
    return $false
}

function Get-MarkdownProtectedRanges {
    param([string]$Content)
    $ranges = New-Object System.Collections.Generic.List[object]
    $openingPattern = New-Object regex '(?m)^[ \t]{0,3}(?<fence>`{3,}|~{3,})[^\r\n]*(?:\r?\n|$)'
    $position = 0
    while ($position -lt $Content.Length) {
        $opening = $openingPattern.Match($Content, $position)
        if (-not $opening.Success) { break }
        $fence = $opening.Groups['fence'].Value
        $fenceCharacter = [regex]::Escape($fence.Substring(0, 1))
        $closingPattern = New-Object regex (('(?m)^[ \t]{0,3}{0}{{{1},}}[ \t]*\r?$' -f $fenceCharacter, $fence.Length))
        $closing = $closingPattern.Match($Content, $opening.Index + $opening.Length)
        if ($closing.Success) {
            $end = $closing.Index + $closing.Length
            if ($end -lt $Content.Length -and $Content[$end] -eq "`n") { $end++ }
        }
        else { $end = $Content.Length }
        $ranges.Add([pscustomobject]@{ Start = $opening.Index; End = $end })
        $position = $end
    }
    $inlineCodePattern = New-Object regex '(?s)(?<ticks>`+)(?!`).*?\k<ticks>(?!`)'
    foreach ($match in $inlineCodePattern.Matches($Content)) {
        if (-not (Test-IndexInRanges -Index $match.Index -Ranges $ranges.ToArray())) {
            $ranges.Add([pscustomobject]@{ Start = $match.Index; End = $match.Index + $match.Length })
        }
    }
    foreach ($pattern in @('(?s)<!--.*?(?:-->|$)', '(?is)<(?:pre|code)\b[^>]*>.*?</(?:pre|code)\s*>')) {
        foreach ($match in [regex]::Matches($Content, $pattern)) {
            $ranges.Add([pscustomobject]@{ Start = $match.Index; End = $match.Index + $match.Length })
        }
    }
    return $ranges.ToArray()
}

function Resolve-MarkdownTarget {
    param([string]$SourcePath, [string]$Destination, $Index)
    $split = Split-MarkdownDestination $Destination
    if (Test-ExternalDestination $split.Path) { return [pscustomobject]@{ Count = 0; Path = $null; External = $true } }
    $decoded = $split.Path
    try { $decoded = [Uri]::UnescapeDataString($decoded) } catch {}
    if ($decoded.StartsWith('/')) {
        $candidate = Normalize-VaultRelativePath $decoded.TrimStart('/')
    }
    else {
        $sourceDirectory = Get-PosixDirectoryName $SourcePath
        $candidateInput = $decoded
        if ($sourceDirectory) { $candidateInput = "$sourceDirectory/$decoded" }
        $candidate = Normalize-VaultRelativePath $candidateInput
    }
    if ($null -ne $candidate -and $Index.Exact.ContainsKey($candidate)) {
        return [pscustomobject]@{ Count = 1; Path = $Index.Exact[$candidate]; External = $false }
    }
    return [pscustomobject]@{ Count = 0; Path = $null; External = $false }
}

function Rewrite-NoteLinks {
    param(
        [string]$OldSourcePath,
        [string]$NewSourcePath,
        [string]$Content,
        $OldIndex,
        $DirectoryMoves,
        $FileMoves
    )
    $wikiPattern = '(?<embed>!)?\[\[(?<inside>[^\]\r\n]+)\]\]'
    $protectedRanges = @(Get-MarkdownProtectedRanges $Content)
    $content = [regex]::Replace($Content, $wikiPattern, {
        param($match)
        if (Test-IndexInRanges -Index $match.Index -Ranges $protectedRanges) { return $match.Value }
        $inside = $match.Groups['inside'].Value
        $alias = ''
        $targetWithHeading = $inside
        $pipeIndex = $inside.IndexOf('|')
        if ($pipeIndex -ge 0) {
            $targetWithHeading = $inside.Substring(0, $pipeIndex)
            $alias = $inside.Substring($pipeIndex)
        }
        $heading = ''
        $target = $targetWithHeading
        $headingIndex = $targetWithHeading.IndexOf('#')
        if ($headingIndex -ge 0) {
            $target = $targetWithHeading.Substring(0, $headingIndex)
            $heading = $targetWithHeading.Substring($headingIndex)
        }
        if (-not ($target.Contains('/') -or $target.Contains('\'))) { return $match.Value }
        $resolved = Resolve-WikiTarget -SourcePath $OldSourcePath -Target $target -Index $OldIndex
        if ($resolved.Count -ne 1) { return $match.Value }
        $mapped = Get-MappedPath -RelativePath $resolved.Path -DirectoryMoves $DirectoryMoves -FileMoves $FileMoves
        if ([string]::IsNullOrEmpty([IO.Path]::GetExtension($target)) -and $mapped.EndsWith('.md', [StringComparison]::OrdinalIgnoreCase)) {
            $mapped = $mapped.Substring(0, $mapped.Length - 3)
        }
        $prefix = if ($match.Groups['embed'].Success) { '!' } else { '' }
        return $prefix + '[[' + $mapped + $heading + $alias + ']]'
    })

    $markdownPattern = '(?<embed>!)?\[(?<label>[^\]\r\n]*)\]\(\s*(?<destination><[^>\r\n]+>|(?:[^()\s\r\n]|\([^()\r\n]*\))+)(?<title>\s+(?:"[^"\r\n]*"|''[^''\r\n]*''|\([^\)\r\n]*\)))?\s*\)'
    $protectedRanges = @(Get-MarkdownProtectedRanges $content)
    $content = [regex]::Replace($content, $markdownPattern, {
        param($match)
        if (Test-IndexInRanges -Index $match.Index -Ranges $protectedRanges) { return $match.Value }
        $destination = $match.Groups['destination'].Value
        $split = Split-MarkdownDestination $destination
        if (Test-ExternalDestination $split.Path) { return $match.Value }
        $resolved = Resolve-MarkdownTarget -SourcePath $OldSourcePath -Destination $destination -Index $OldIndex
        if ($resolved.Count -ne 1) { return $match.Value }
        $newTarget = Get-MappedPath -RelativePath $resolved.Path -DirectoryMoves $DirectoryMoves -FileMoves $FileMoves
        if ($split.Path.StartsWith('/')) {
            $newDestination = '/' + $newTarget
        }
        else {
            $newDestination = Get-RelativePosixPath -FromDirectory (Get-PosixDirectoryName $NewSourcePath) -ToPath $newTarget
        }
        $newDestination += $split.Suffix
        $needsWrapper = $split.Wrapped -or $newDestination -match '[ ()]'
        if ($needsWrapper) { $newDestination = '<' + $newDestination + '>' }
        $prefix = if ($match.Groups['embed'].Success) { '!' } else { '' }
        return $prefix + '[' + $match.Groups['label'].Value + '](' + $newDestination + $match.Groups['title'].Value + ')'
    })

    $referencePattern = '(?m)^(?<prefix>[ \t]*\[[^\]\r\n]+\]:[ \t]*)(?<destination><[^>\r\n]+>|[^ \t\r\n]+)(?<rest>[^\r\n]*)$'
    $protectedRanges = @(Get-MarkdownProtectedRanges $content)
    $content = [regex]::Replace($content, $referencePattern, {
        param($match)
        if (Test-IndexInRanges -Index $match.Index -Ranges $protectedRanges) { return $match.Value }
        $destination = $match.Groups['destination'].Value
        $split = Split-MarkdownDestination $destination
        if (Test-ExternalDestination $split.Path) { return $match.Value }
        $resolved = Resolve-MarkdownTarget -SourcePath $OldSourcePath -Destination $destination -Index $OldIndex
        if ($resolved.Count -ne 1) { return $match.Value }
        $newTarget = Get-MappedPath -RelativePath $resolved.Path -DirectoryMoves $DirectoryMoves -FileMoves $FileMoves
        if ($split.Path.StartsWith('/')) { $newDestination = '/' + $newTarget }
        else { $newDestination = Get-RelativePosixPath -FromDirectory (Get-PosixDirectoryName $NewSourcePath) -ToPath $newTarget }
        $newDestination += $split.Suffix
        if ($split.Wrapped -or $newDestination -match '[ ()]') { $newDestination = '<' + $newDestination + '>' }
        return $match.Groups['prefix'].Value + $newDestination + $match.Groups['rest'].Value
    })

    $htmlPattern = '(?i)(?<prefix>\b(?:href|src)\s*=\s*["''])(?<destination>[^"'']+)(?<suffix>["''])'
    $protectedRanges = @(Get-MarkdownProtectedRanges $content)
    $content = [regex]::Replace($content, $htmlPattern, {
        param($match)
        if (Test-IndexInRanges -Index $match.Index -Ranges $protectedRanges) { return $match.Value }
        $destination = $match.Groups['destination'].Value
        $split = Split-MarkdownDestination $destination
        if (Test-ExternalDestination $split.Path) { return $match.Value }
        $resolved = Resolve-MarkdownTarget -SourcePath $OldSourcePath -Destination $destination -Index $OldIndex
        if ($resolved.Count -ne 1) { return $match.Value }
        $newTarget = Get-MappedPath -RelativePath $resolved.Path -DirectoryMoves $DirectoryMoves -FileMoves $FileMoves
        if ($split.Path.StartsWith('/')) { $newDestination = '/' + $newTarget }
        else { $newDestination = Get-RelativePosixPath -FromDirectory (Get-PosixDirectoryName $NewSourcePath) -ToPath $newTarget }
        $newDestination += $split.Suffix
        return $match.Groups['prefix'].Value + $newDestination + $match.Groups['suffix'].Value
    })
    return $content
}

function Get-LinkRecords {
    param([string]$SourcePath, [string]$Content, $Index)
    $records = New-Object System.Collections.Generic.List[object]
    $protectedRanges = @(Get-MarkdownProtectedRanges $Content)
    $wikiOrdinal = 0
    foreach ($match in [regex]::Matches($Content, '(?<embed>!)?\[\[(?<inside>[^\]\r\n]+)\]\]')) {
        if (Test-IndexInRanges -Index $match.Index -Ranges $protectedRanges) { continue }
        $inside = $match.Groups['inside'].Value
        $target = ($inside -split '\|', 2)[0]
        $target = ($target -split '#', 2)[0]
        $resolved = Resolve-WikiTarget -SourcePath $SourcePath -Target $target -Index $Index
        $records.Add([pscustomobject]@{ Type = 'wiki'; Ordinal = $wikiOrdinal; ResolvedCount = $resolved.Count; ResolvedPath = $resolved.Path; Embed = $match.Groups['embed'].Success; Raw = $inside })
        $wikiOrdinal++
    }
    $markdownOrdinal = 0
    foreach ($match in [regex]::Matches($Content, '(?<embed>!)?\[(?<label>[^\]\r\n]*)\]\(\s*(?<destination><[^>\r\n]+>|(?:[^()\s\r\n]|\([^()\r\n]*\))+)(?<title>\s+(?:"[^"\r\n]*"|''[^''\r\n]*''|\([^\)\r\n]*\)))?\s*\)')) {
        if (Test-IndexInRanges -Index $match.Index -Ranges $protectedRanges) { continue }
        $destination = $match.Groups['destination'].Value
        $resolved = Resolve-MarkdownTarget -SourcePath $SourcePath -Destination $destination -Index $Index
        if (-not $resolved.External) {
            $records.Add([pscustomobject]@{ Type = 'markdown'; Ordinal = $markdownOrdinal; ResolvedCount = $resolved.Count; ResolvedPath = $resolved.Path; Embed = $match.Groups['embed'].Success; Raw = $destination })
        }
        $markdownOrdinal++
    }
    $referenceOrdinal = 0
    foreach ($match in [regex]::Matches($Content, '(?m)^[ \t]*\[[^\]\r\n]+\]:[ \t]*(?<destination><[^>\r\n]+>|[^ \t\r\n]+)[^\r\n]*$')) {
        if (Test-IndexInRanges -Index $match.Index -Ranges $protectedRanges) { continue }
        $destination = $match.Groups['destination'].Value
        $resolved = Resolve-MarkdownTarget -SourcePath $SourcePath -Destination $destination -Index $Index
        if (-not $resolved.External) {
            $records.Add([pscustomobject]@{ Type = 'reference'; Ordinal = $referenceOrdinal; ResolvedCount = $resolved.Count; ResolvedPath = $resolved.Path; Embed = $false; Raw = $destination })
        }
        $referenceOrdinal++
    }
    $htmlOrdinal = 0
    foreach ($match in [regex]::Matches($Content, '(?i)\b(?:href|src)\s*=\s*["''](?<destination>[^"'']+)["'']')) {
        if (Test-IndexInRanges -Index $match.Index -Ranges $protectedRanges) { continue }
        $destination = $match.Groups['destination'].Value
        $resolved = Resolve-MarkdownTarget -SourcePath $SourcePath -Destination $destination -Index $Index
        if (-not $resolved.External) {
            $records.Add([pscustomobject]@{ Type = 'html'; Ordinal = $htmlOrdinal; ResolvedCount = $resolved.Count; ResolvedPath = $resolved.Path; Embed = $false; Raw = $destination })
        }
        $htmlOrdinal++
    }
    return $records.ToArray()
}

function Test-LinkSimulation {
    param($Notes, $OldIndex, $NewIndex, $DirectoryMoves, $FileMoves, $Transformations)
    $broken = New-Object System.Collections.Generic.List[object]
    foreach ($note in $Notes) {
        $oldPath = $note.RelativePath
        $newPath = Get-MappedPath -RelativePath $oldPath -DirectoryMoves $DirectoryMoves -FileMoves $FileMoves
        $oldRecords = @(Get-LinkRecords -SourcePath $oldPath -Content $note.Text -Index $OldIndex)
        $newText = $Transformations[$oldPath].Text
        $newRecords = @(Get-LinkRecords -SourcePath $newPath -Content $newText -Index $NewIndex)
        foreach ($oldRecord in $oldRecords) {
            if ($oldRecord.ResolvedCount -ne 1) { continue }
            $newRecord = $newRecords | Where-Object { $_.Type -eq $oldRecord.Type -and $_.Ordinal -eq $oldRecord.Ordinal } | Select-Object -First 1
            $expectedTarget = Get-MappedPath -RelativePath $oldRecord.ResolvedPath -DirectoryMoves $DirectoryMoves -FileMoves $FileMoves
            if ($null -eq $newRecord -or $newRecord.ResolvedCount -ne 1 -or -not $newRecord.ResolvedPath.Equals($expectedTarget, [StringComparison]::OrdinalIgnoreCase)) {
                $broken.Add([pscustomobject]@{ Source = $oldPath; Type = $oldRecord.Type; Target = $oldRecord.Raw; Expected = $expectedTarget })
            }
        }
    }
    return $broken.ToArray()
}

function Convert-ConfigPaths {
    param($Value, $DirectoryMoves, $FileMoves, [string]$ContextName = '')
    if ($null -eq $Value) { return $null }
    if ($Value -is [string]) {
        $text = [string]$Value
        $pathContexts = @('file', 'path', 'folder', 'source', 'newfilefolderpath', 'attachmentfolderpath', 'template', 'lastopenfiles')
        if ($pathContexts -contains $ContextName.ToLowerInvariant() -and $text -match '^[^\r\n]+$') {
            $normalized = $text.Replace('\', '/')
            $mapped = Get-MappedPath -RelativePath $normalized -DirectoryMoves $DirectoryMoves -FileMoves $FileMoves
            if (-not $mapped.Equals($normalized, [StringComparison]::OrdinalIgnoreCase)) { return $mapped }
        }
        return $Value
    }
    if ($Value -is [Collections.IDictionary]) {
        foreach ($key in @($Value.Keys)) { $Value[$key] = Convert-ConfigPaths -Value $Value[$key] -DirectoryMoves $DirectoryMoves -FileMoves $FileMoves -ContextName ([string]$key) }
        return $Value
    }
    if ($Value -is [pscustomobject]) {
        foreach ($property in $Value.PSObject.Properties) { $property.Value = Convert-ConfigPaths -Value $property.Value -DirectoryMoves $DirectoryMoves -FileMoves $FileMoves -ContextName $property.Name }
        return $Value
    }
    if ($Value -is [Collections.IList]) {
        for ($i = 0; $i -lt $Value.Count; $i++) { $Value[$i] = Convert-ConfigPaths -Value $Value[$i] -DirectoryMoves $DirectoryMoves -FileMoves $FileMoves -ContextName $ContextName }
        return $Value
    }
    return $Value
}

function Read-JsonFile {
    param([string]$Path, $DefaultValue)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $DefaultValue }
    try { return (Get-Content -Raw -LiteralPath $Path -Encoding UTF8 | ConvertFrom-Json) }
    catch { Stop-Zf "Invalid JSON configuration file: $Path" }
}

function Write-JsonFile {
    param([string]$Path, $Value)
    $json = $Value | ConvertTo-Json -Depth 100
    Write-Utf8NoBom -Path $Path -Text ($json + [Environment]::NewLine)
}

function Set-ObjectProperty {
    param($Object, [string]$Name, $Value)
    if ($null -ne $Object.PSObject.Properties[$Name]) { $Object.$Name = $Value }
    else { $Object | Add-Member -NotePropertyName $Name -NotePropertyValue $Value }
}

function Set-CorePluginEnabled {
    param([string]$ConfigPath, [string[]]$PluginIds)
    $raw = if (Test-Path -LiteralPath $ConfigPath) { [IO.File]::ReadAllText($ConfigPath) } else { '{}' }
    if ($raw.TrimStart().StartsWith('[')) {
        $values = New-Object System.Collections.Generic.List[string]
        foreach ($item in @($raw | ConvertFrom-Json)) { if (-not $values.Contains([string]$item)) { $values.Add([string]$item) } }
        foreach ($id in $PluginIds) { if (-not $values.Contains($id)) { $values.Add($id) } }
        Write-JsonFile -Path $ConfigPath -Value @($values)
    }
    else {
        $config = Read-JsonFile -Path $ConfigPath -DefaultValue ([pscustomobject]@{})
        foreach ($id in $PluginIds) { Set-ObjectProperty -Object $config -Name $id -Value $true }
        Write-JsonFile -Path $ConfigPath -Value $config
    }
}

function Set-FirstMarkdownLeafToHome {
    param($Node, [string]$HomePath)
    if ($null -eq $Node) { return $false }
    if ($Node -is [pscustomobject]) {
        if ($Node.PSObject.Properties.Name -contains 'state' -and $null -ne $Node.state) {
            $stateObject = $Node.state
            if ($stateObject -is [pscustomobject] -and $stateObject.PSObject.Properties.Name -contains 'type' -and $stateObject.type -eq 'markdown') {
                if ($stateObject.PSObject.Properties.Name -contains 'state' -and $stateObject.state -is [pscustomobject]) {
                    Set-ObjectProperty -Object $stateObject.state -Name 'file' -Value $HomePath
                    if ($Node.PSObject.Properties.Name -contains 'title') { $Node.title = [IO.Path]::GetFileNameWithoutExtension($HomePath) }
                    return $true
                }
            }
        }
        foreach ($property in $Node.PSObject.Properties) {
            if (Set-FirstMarkdownLeafToHome -Node $property.Value -HomePath $HomePath) { return $true }
        }
    }
    elseif ($Node -is [Collections.IEnumerable] -and -not ($Node -is [string])) {
        foreach ($child in $Node) { if (Set-FirstMarkdownLeafToHome -Node $child -HomePath $HomePath) { return $true } }
    }
    return $false
}

function Invoke-RobocopyMirror {
    param([string]$Source, [string]$Destination, [bool]$Mirror)
    $arguments = @($Source, $Destination)
    if ($Mirror) { $arguments += '/MIR' } else { $arguments += '/E' }
    $arguments += @('/COPY:DAT', '/DCOPY:DAT', '/XJ', '/R:1', '/W:1', '/NFL', '/NDL', '/NJH', '/NJS', '/NP')
    & robocopy.exe @arguments | Out-Null
    $code = $LASTEXITCODE
    if ($code -gt 7) { Stop-Zf "Robocopy failed with exit code $code." }
    return $code
}

function Invoke-VerifiedBackup {
    param([string]$VaultPath, [string]$BackupPath)
    if (Test-Path -LiteralPath $BackupPath) { Stop-Zf "Backup destination already exists: $BackupPath" }
    [IO.Directory]::CreateDirectory($BackupPath) | Out-Null
    $null = Invoke-RobocopyMirror -Source $VaultPath -Destination $BackupPath -Mirror $false
    $backupManifest = Get-TreeManifest $BackupPath
    $comparison = Compare-TreeManifests -Expected $script:SourceManifest -Actual $backupManifest
    if (-not $comparison.IsEqual) {
        Stop-Zf ('Backup verification failed. Missing files: {0}; extra files: {1}; changed files: {2}; missing directories: {3}; extra directories: {4}.' -f $comparison.MissingFiles.Count, $comparison.ExtraFiles.Count, $comparison.ChangedFiles.Count, $comparison.MissingDirectories.Count, $comparison.ExtraDirectories.Count)
    }
    return $backupManifest
}

function Invoke-AutomaticRollback {
    if (-not $script:MutationStarted -or [string]::IsNullOrEmpty($script:BackupPath) -or -not (Test-Path -LiteralPath $script:BackupPath -PathType Container)) { return $false }
    Write-Host ''
    Write-Host 'A protected file operation failed. Restoring the verified recovery source automatically...'
    try {
        $null = Invoke-RobocopyMirror -Source $script:BackupPath -Destination $script:VaultPath -Mirror $true
        $restoredManifest = Get-TreeManifest $script:VaultPath
        $comparison = Compare-TreeManifests -Expected $script:SourceManifest -Actual $restoredManifest
        if (-not $comparison.IsEqual) { throw 'The automatic rollback copy did not match the verified backup.' }
        Write-Host 'Automatic rollback completed and verified. The vault matches its state before the failed operation.'
        return $true
    }
    catch {
        Write-Host ('CRITICAL: Automatic rollback could not be verified: ' + $_.Exception.Message) -ForegroundColor Red
        Write-Host ('Do not open Obsidian. Preserve both folders and restore manually from: ' + $script:BackupPath) -ForegroundColor Red
        return $false
    }
}

function Show-Help {
    Write-Host @'
Zero-Friction Obsidian Organizer

Usage:
  Zero-Friction-Obsidian-Organizer.bat
  Zero-Friction-Obsidian-Organizer.bat "C:\Path\To\Vault"
  Zero-Friction-Obsidian-Organizer.bat "C:\Path\To\Vault" /DRY-RUN
  Zero-Friction-Obsidian-Organizer.bat "C:\Path\To\Vault" /YES
  Zero-Friction-Obsidian-Organizer.bat "C:\Path\To\Vault" /VERIFY
  Zero-Friction-Obsidian-Organizer.bat "C:\Path\To\Vault" /RESTORE

Options:
  /DRY-RUN   Validate and show the exact plan without changing or backing up anything.
  /YES       Run non-interactively after all safety checks pass.
  /VERIFY    Audit the managed files, recorded backup, settings, and JSON without changing anything.
  /RESTORE   Restore the recorded pre-migration backup after creating a verified emergency snapshot.
  /HELP      Show this help.

If no path is supplied, the tool checks the BAT folder and then the current folder.
Read the included README before use.
'@
}

function Main {
    $arguments = @($env:ZF_ARG1, $env:ZF_ARG2, $env:ZF_ARG3, $env:ZF_ARG4) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }
    $dryRun = $false
    $assumeYes = $false
    $verifyOnly = $false
    $restoreMode = $false
    $vaultArgument = $null
    foreach ($argument in $arguments) {
        switch ($argument.ToUpperInvariant()) {
            '/DRY-RUN' { $dryRun = $true; continue }
            '/YES' { $assumeYes = $true; continue }
            '/VERIFY' { $verifyOnly = $true; continue }
            '/RESTORE' { $restoreMode = $true; continue }
            '/HELP' { Show-Help; return 0 }
            '-H' { Show-Help; return 0 }
            default {
                if ($argument.StartsWith('/')) { Stop-Zf "Unknown option: $argument" }
                if ($null -ne $vaultArgument) { Stop-Zf 'Only one vault path may be supplied.' }
                $vaultArgument = $argument
            }
        }
    }

    $batchPath = Get-FullPathSafe $env:ZF_BATCH_FILE
    $batchDirectory = Split-Path -Parent $batchPath
    $candidates = New-Object System.Collections.Generic.List[string]
    if ($null -ne $vaultArgument) { $candidates.Add($vaultArgument) }
    else {
        $candidates.Add($batchDirectory)
        $candidates.Add((Get-Location).Path)
    }
    $vault = $null
    foreach ($candidate in @($candidates | Select-Object -Unique)) {
        try { $full = Get-FullPathSafe $candidate } catch { continue }
        if ((Test-Path -LiteralPath $full -PathType Container) -and (Test-Path -LiteralPath (Join-Path $full '.obsidian') -PathType Container)) {
            $vault = (Get-Item -LiteralPath $full -Force).FullName
            break
        }
    }
    if ($null -eq $vault) { Stop-Zf 'No Obsidian vault was found. Supply a vault path or place the BAT file in the vault root.' }
    if ($restoreMode -and $dryRun) { Stop-Zf '/RESTORE and /DRY-RUN cannot be used together.' }
    if ($restoreMode -and $verifyOnly) { Stop-Zf '/RESTORE and /VERIFY cannot be used together.' }
    $script:VaultPath = (Get-FullPathSafe $vault).TrimEnd('\')
    $vaultParent = Split-Path -Parent $script:VaultPath
    if ([string]::IsNullOrEmpty($vaultParent)) { Stop-Zf 'A drive root cannot be migrated as a vault.' }
    if ($script:VaultPath.Equals([IO.Path]::GetPathRoot($script:VaultPath).TrimEnd('\'), [StringComparison]::OrdinalIgnoreCase)) { Stop-Zf 'A drive root cannot be migrated as a vault.' }
    if ($script:VaultPath.StartsWith('\\')) { Stop-Zf 'UNC/network vault paths are not supported. Copy the vault to a stable local drive first.' }
    if (-not ([IO.Path]::GetPathRoot($script:VaultPath) -match '^[A-Za-z]:\\$')) { Stop-Zf 'Only local drive-letter vault paths are supported.' }

    Write-ZfLine ('Zero-Friction Obsidian Organizer ' + $script:ToolVersion)
    Write-ZfLine ('Vault: ' + $script:VaultPath)
    Write-ZfLine ''

    Write-ZfStep 1 8 'Checking the environment and vault boundaries...'
    if (Get-Process -Name Obsidian -ErrorAction SilentlyContinue) { Stop-Zf 'Obsidian is running. Close every Obsidian window and run the tool again.' }
    if (-not (Get-Command robocopy.exe -ErrorAction SilentlyContinue)) { Stop-Zf 'Robocopy is unavailable. This Windows component is required for a verified backup.' }
    $vaultItem = Get-Item -LiteralPath $script:VaultPath -Force
    if (($vaultItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { Stop-Zf 'The vault root is a symbolic link, junction, or other reparse point. Use its real local path.' }
    $reparsePoints = @(Get-ChildItem -LiteralPath $script:VaultPath -Force -Recurse -ErrorAction Stop | Where-Object { ($_.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0 })
    if ($reparsePoints.Count -gt 0) { Stop-Zf 'The vault contains a symbolic link, junction, or other reparse point. Remove it or keep this vault manual; the tool will not risk an incomplete backup.' }
    $statePath = Join-Path $script:VaultPath '_System\zero-friction-state.json'
    if (Test-Path -LiteralPath $statePath -PathType Leaf) {
        $state = Read-JsonFile -Path $statePath -DefaultValue $null
        if ($null -eq $state -or $state.tool -ne $script:ToolName) { Stop-Zf 'An unrecognized zero-friction state file exists. No changes were made.' }
        $required = @($state.home, $state.captureTemplate, $state.dailyTemplate, $state.recentNotesBase, $state.inboxBase, $state.report)
        $missingStateFiles = @($required | Where-Object { [string]::IsNullOrEmpty($_) -or -not (Test-Path -LiteralPath (Join-VaultPath $_) -PathType Leaf) })
        if ($missingStateFiles.Count -gt 0) {
            if ($restoreMode) { Write-ZfLine 'Warning: one or more managed files are missing. Restore mode will continue using the intact state record and verified backup.' }
            else { Stop-Zf 'This vault has a migration state file, but one or more managed files are missing. Run the organizer with /RESTORE to recover the recorded backup.' }
        }
        if ($verifyOnly) {
            if ([string]::IsNullOrEmpty($state.backup) -or -not (Test-Path -LiteralPath $state.backup -PathType Container)) { Stop-Zf 'The recorded pre-migration backup is missing.' }
            $verifiedBackupManifest = Get-TreeManifest $state.backup
            if ($verifiedBackupManifest.Files.Count -ne [int]$state.sourceFileCount -or $verifiedBackupManifest.Directories.Count -ne [int]$state.sourceDirectoryCount) { Stop-Zf 'The recorded backup file or directory count no longer matches the migration record.' }
            $verifiedManifestLines = @($verifiedBackupManifest.Directories | Sort-Object | ForEach-Object { 'D|' + $_ }) + @($verifiedBackupManifest.Files.Keys | Sort-Object | ForEach-Object { 'F|' + $_ + '|' + $verifiedBackupManifest.Files[$_].Length + '|' + $verifiedBackupManifest.Files[$_].Hash })
            $verifiedManifestHash = Get-Sha256ForBytes ([Text.UTF8Encoding]::new($false).GetBytes(($verifiedManifestLines -join "`n")))
            if ($verifiedManifestHash -ne $state.backupManifestHash) { Stop-Zf 'The recorded backup no longer matches its verified manifest hash.' }
            $invalidJson = New-Object System.Collections.Generic.List[string]
            foreach ($jsonFile in @(Get-ChildItem -LiteralPath (Join-Path $script:VaultPath '.obsidian') -Force -Recurse -File -Filter '*.json')) {
                try { $null = [IO.File]::ReadAllText($jsonFile.FullName) | ConvertFrom-Json }
                catch { $invalidJson.Add((Get-RelativePathZf -Root $script:VaultPath -Path $jsonFile.FullName)) }
            }
            if ($invalidJson.Count -gt 0) { Stop-Zf ('Managed-file audit found invalid Obsidian JSON: ' + ($invalidJson -join ', ')) }
            $appAudit = Read-JsonFile -Path (Join-Path $script:VaultPath '.obsidian\app.json') -DefaultValue $null
            $zkAudit = Read-JsonFile -Path (Join-Path $script:VaultPath '.obsidian\zk-prefixer.json') -DefaultValue $null
            if ($null -eq $appAudit -or $appAudit.newFileFolderPath -ne 'Inbox' -or $appAudit.attachmentFolderPath -ne '_System/Attachments') { Stop-Zf 'Managed-file audit found unexpected new-note or attachment settings.' }
            if ($null -eq $zkAudit -or $zkAudit.folder -ne 'Inbox' -or $zkAudit.format -ne 'YYYY-MM-DD HHmmss') { Stop-Zf 'Managed-file audit found unexpected unique-note settings.' }
            Write-ZfLine 'VERIFY PASSED'
            Write-ZfLine ('  Managed files present: ' + $required.Count)
            Write-ZfLine '  Invalid Obsidian JSON files: 0'
            Write-ZfLine ('  Recorded backup verified: ' + $state.backup)
            return 0
        }
        if ($restoreMode) {
            if ([string]::IsNullOrEmpty($state.backup) -or -not (Test-Path -LiteralPath $state.backup -PathType Container)) { Stop-Zf 'The recorded pre-migration backup is missing. No restoration was attempted.' }
            $recordedBackupPath = Get-FullPathSafe ([string]$state.backup)
            $expectedBackupPrefix = (Split-Path -Leaf $script:VaultPath) + '.backup-before-zero-friction.'
            if (-not (Split-Path -Parent $recordedBackupPath).Equals($vaultParent, [StringComparison]::OrdinalIgnoreCase) -or -not (Split-Path -Leaf $recordedBackupPath).StartsWith($expectedBackupPrefix, [StringComparison]::OrdinalIgnoreCase)) { Stop-Zf 'The recorded backup path is outside the expected sibling backup location. No restoration was attempted.' }
            $recordedBackupItem = Get-Item -LiteralPath $recordedBackupPath -Force
            if (($recordedBackupItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { Stop-Zf 'The recorded backup is a symbolic link, junction, or other reparse point. No restoration was attempted.' }
            $recordedBackupReparsePoints = @(Get-ChildItem -LiteralPath $recordedBackupPath -Force -Recurse -ErrorAction Stop | Where-Object { ($_.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0 })
            if ($recordedBackupReparsePoints.Count -gt 0) { Stop-Zf 'The recorded backup contains a symbolic link, junction, or other reparse point. No restoration was attempted.' }
            $recordedBackupManifest = Get-TreeManifest $recordedBackupPath
            if ($recordedBackupManifest.Files.Count -ne [int]$state.sourceFileCount -or $recordedBackupManifest.Directories.Count -ne [int]$state.sourceDirectoryCount) { Stop-Zf 'The recorded backup file or directory count no longer matches the migration record. No restoration was attempted.' }
            if (-not [string]::IsNullOrEmpty($state.backupManifestHash)) {
                $manifestLines = @($recordedBackupManifest.Directories | Sort-Object | ForEach-Object { 'D|' + $_ }) + @($recordedBackupManifest.Files.Keys | Sort-Object | ForEach-Object { 'F|' + $_ + '|' + $recordedBackupManifest.Files[$_].Length + '|' + $recordedBackupManifest.Files[$_].Hash })
                $manifestText = $manifestLines -join "`n"
                $manifestHash = Get-Sha256ForBytes ([Text.UTF8Encoding]::new($false).GetBytes($manifestText))
                if ($manifestHash -ne $state.backupManifestHash) { Stop-Zf 'The recorded backup no longer matches its verified manifest hash. No restoration was attempted.' }
            }
            if (-not $assumeYes) {
                Write-ZfLine ('Recorded backup: ' + $state.backup)
                $restoreConfirmation = Read-Host 'Type RESTORE to snapshot the current vault and restore the recorded pre-migration backup'
                if ($restoreConfirmation -cne 'RESTORE') { Write-ZfLine 'Cancelled. No files were changed.'; return 3 }
            }
            $currentManifest = Get-TreeManifest $script:VaultPath
            $restoreTimestamp = Get-Date -Format 'yyyyMMdd-HHmmss'
            $emergencySnapshot = Get-UniqueSiblingDirectoryPath -Parent $vaultParent -BaseName ((Split-Path -Leaf $script:VaultPath) + '.snapshot-before-zero-friction-restore.' + $restoreTimestamp)
            $script:SourceManifest = $currentManifest
            $null = Invoke-VerifiedBackup -VaultPath $script:VaultPath -BackupPath $emergencySnapshot
            $script:SourceManifest = $currentManifest
            $script:BackupPath = $emergencySnapshot
            $script:MutationStarted = $true
            $null = Invoke-RobocopyMirror -Source $recordedBackupPath -Destination $script:VaultPath -Mirror $true
            if ($script:TestFailureStage -eq 'AfterRestoreCopy') { throw 'Injected test failure after restore copy.' }
            $restored = Get-TreeManifest $script:VaultPath
            $restoreComparison = Compare-TreeManifests -Expected $recordedBackupManifest -Actual $restored
            if (-not $restoreComparison.IsEqual) { Stop-Zf ('Restoration could not be verified. Preserve the emergency snapshot: ' + $emergencySnapshot) }
            $script:MutationStarted = $false
            Write-ZfLine 'RESTORE COMPLETED AND VERIFIED'
            Write-ZfLine ('  Restored backup: ' + $recordedBackupPath)
            Write-ZfLine ('  Emergency snapshot of the migrated vault: ' + $emergencySnapshot)
            return 0
        }
        Write-ZfLine 'This vault was already migrated. Managed files and the state record are present.'
        Write-ZfLine ('Recorded backup: ' + $state.backup)
        return 0
    }
    if ($verifyOnly) { Stop-Zf 'No completed Zero-Friction migration state was found. /VERIFY is only available after a successful migration.' }
    if ($restoreMode) { Stop-Zf 'No completed Zero-Friction migration state was found. /RESTORE cannot identify a verified backup safely.' }

    $vaultProbe = Join-Path $script:VaultPath ('.zero-friction-write-test-' + [Guid]::NewGuid().ToString('N') + '.tmp')
    $parentProbe = Join-Path $vaultParent ('.zero-friction-write-test-' + [Guid]::NewGuid().ToString('N') + '.tmp')
    try {
        [IO.File]::WriteAllText($vaultProbe, 'test'); [IO.File]::Delete($vaultProbe)
        [IO.File]::WriteAllText($parentProbe, 'test'); [IO.File]::Delete($parentProbe)
    }
    catch { Stop-Zf 'The vault and its parent folder must both be writable so the migration and sibling backup can be completed.' }

    Write-ZfStep 2 8 'Inventorying files, folders, settings, and automatic integrations...'
    $script:SourceManifest = Get-TreeManifest $script:VaultPath
    foreach ($configurationJson in @(Get-ChildItem -LiteralPath (Join-Path $script:VaultPath '.obsidian') -Force -Recurse -File -Filter '*.json')) {
        try { $null = [IO.File]::ReadAllText($configurationJson.FullName) | ConvertFrom-Json }
        catch { Stop-Zf "Obsidian or plugin configuration contains invalid JSON: $(Get-RelativePathZf -Root $script:VaultPath -Path $configurationJson.FullName). Repair or restore that file before migration." }
    }
    $sourceBytes = [int64](($script:SourceManifest.Files.Values | Measure-Object -Property Length -Sum).Sum)
    $drive = Get-PSDrive -Name ([IO.Path]::GetPathRoot($vaultParent).Substring(0, 1))
    $requiredFree = $sourceBytes + 104857600
    if ($drive.Free -lt $requiredFree) { Stop-Zf ('Not enough free space for a verified sibling backup. Required: at least {0:N0} bytes; available: {1:N0} bytes.' -f $requiredFree, $drive.Free) }

    $reservedFolders = @('.obsidian', '.trash', 'Inbox', 'Archive', '_System')
    $keepReasons = @{}
    foreach ($name in $reservedFolders) { $keepReasons[$name] = 'managed or hidden system folder' }
    $topDirectories = @(Get-ChildItem -LiteralPath $script:VaultPath -Force -Directory)
    foreach ($directory in $topDirectories) {
        if ($directory.Name.StartsWith('.')) { $keepReasons[$directory.Name] = 'hidden folder' }
    }
    if ($batchPath.StartsWith($script:VaultPath + '\', [StringComparison]::OrdinalIgnoreCase)) {
        $batchRelative = Get-RelativePathZf -Root $script:VaultPath -Path $batchPath
        if ($batchRelative.Contains('/')) { $keepReasons[$batchRelative.Split('/')[0]] = 'contains the running organizer' }
    }

    $keepFileCandidates = @(
        (Join-Path $script:VaultPath '.zero-friction-keep-folders.txt'),
        (Join-Path $batchDirectory 'Zero-Friction-Obsidian-Organizer.keep.txt')
    ) | Select-Object -Unique
    foreach ($keepFile in $keepFileCandidates) {
        if (-not (Test-Path -LiteralPath $keepFile -PathType Leaf)) { continue }
        foreach ($line in [IO.File]::ReadAllLines($keepFile)) {
            $name = $line.Trim()
            if ($name -eq '' -or $name.StartsWith('#')) { continue }
            if ($name.Contains('/') -or $name.Contains('\') -or $name -eq '.' -or $name -eq '..') { Stop-Zf "Invalid top-level folder name in keep file: $name" }
            if (-not (Test-Path -LiteralPath (Join-Path $script:VaultPath $name) -PathType Container)) { Stop-Zf "Keep file names a folder that does not exist: $name" }
            $keepReasons[$name] = 'listed in the keep file'
        }
    }

    $pluginDataFiles = @(Get-ChildItem -LiteralPath (Join-Path $script:VaultPath '.obsidian\plugins') -Force -Recurse -File -Filter '*.json' -ErrorAction SilentlyContinue | Where-Object { $_.Name -ne 'manifest.json' })
    $pluginStrings = New-Object System.Collections.Generic.List[string]
    foreach ($dataFile in $pluginDataFiles) {
        try {
            $json = [IO.File]::ReadAllText($dataFile.FullName) | ConvertFrom-Json
            foreach ($value in @(Get-AllJsonStrings $json)) { if ($value.Length -le 2048) { $pluginStrings.Add($value.Replace('\', '/').TrimStart('/')) } }
        }
        catch {}
    }
    $canvasStrings = New-Object System.Collections.Generic.List[string]
    foreach ($canvasFile in @(Get-ChildItem -LiteralPath $script:VaultPath -Force -Recurse -File -Filter '*.canvas' -ErrorAction SilentlyContinue)) {
        try {
            $canvasJson = [IO.File]::ReadAllText($canvasFile.FullName) | ConvertFrom-Json
            foreach ($value in @(Get-AllJsonStrings $canvasJson)) { if ($value.Length -le 2048) { $canvasStrings.Add($value.Replace('\', '/').TrimStart('/')) } }
        }
        catch { Stop-Zf "Canvas file contains invalid JSON and cannot be dependency-checked safely: $(Get-RelativePathZf -Root $script:VaultPath -Path $canvasFile.FullName)" }
    }
    $baseTexts = New-Object System.Collections.Generic.List[string]
    foreach ($baseFile in @(Get-ChildItem -LiteralPath $script:VaultPath -Force -Recurse -File -Filter '*.base' -ErrorAction SilentlyContinue)) {
        $baseTexts.Add([IO.File]::ReadAllText($baseFile.FullName))
    }
    foreach ($directory in $topDirectories) {
        if ($keepReasons.ContainsKey($directory.Name)) { continue }
        foreach ($value in $pluginStrings) {
            if (Test-StringMentionsTopFolder -Value $value -FolderName $directory.Name) {
                $keepReasons[$directory.Name] = 'referenced by a community plugin setting'
                break
            }
        }
        if ($keepReasons.ContainsKey($directory.Name)) { continue }
        foreach ($value in $canvasStrings) {
            if (Test-StringMentionsTopFolder -Value $value -FolderName $directory.Name) {
                $keepReasons[$directory.Name] = 'referenced by an Obsidian Canvas'
                break
            }
        }
        if ($keepReasons.ContainsKey($directory.Name)) { continue }
        foreach ($baseText in $baseTexts) {
            if ($baseText.IndexOf($directory.Name, [StringComparison]::OrdinalIgnoreCase) -ge 0) {
                $keepReasons[$directory.Name] = 'referenced by an Obsidian Base query'
                break
            }
        }
        if ($keepReasons.ContainsKey($directory.Name)) { continue }
        $markdownFiles = @(Get-ChildItem -LiteralPath $directory.FullName -Force -Recurse -File -Filter '*.md' -ErrorAction Stop)
        $hasCreatorMetadata = $false
        foreach ($markdown in $markdownFiles) {
            $reader = Read-Utf8TextFile $markdown.FullName
            $prefix = if ($reader.Text.Length -gt 8192) { $reader.Text.Substring(0, 8192) } else { $reader.Text }
            if ($prefix -match '(?m)^created_with\s*:') { $hasCreatorMetadata = $true; break }
        }
        if ($hasCreatorMetadata) {
            $keepReasons[$directory.Name] = 'contains notes generated by an external integration'
            continue
        }
        $immediateSubdirectories = @(Get-ChildItem -LiteralPath $directory.FullName -Force -Directory)
        if ($immediateSubdirectories.Count -ge 2 -and $markdownFiles.Count -ge 10) {
            $keepReasons[$directory.Name] = 'large structured collection'
        }
    }

    $directoryMoves = New-Object System.Collections.Generic.List[object]
    $captureFolderTokens = @('quicknote', 'quicknotes', 'capture', 'captures', 'capturenote', 'capturenotes', 'fleetingnote', 'fleetingnotes', 'dailynote', 'dailynotes')
    foreach ($directory in $topDirectories) {
        if ($keepReasons.ContainsKey($directory.Name)) { continue }
        $source = $directory.Name
        $folderToken = ($directory.Name.ToLowerInvariant() -replace '[^a-z0-9]', '')
        $destinationRoot = if ($captureFolderTokens -contains $folderToken) { 'Inbox' } else { 'Archive' }
        $destination = $destinationRoot + '/' + $directory.Name
        if (Test-Path -LiteralPath (Join-VaultPath $destination)) { Stop-Zf "Destination collision: $destination already exists. Add '$source' to the keep file or resolve the collision." }
        $directoryMoves.Add([pscustomobject]@{ Source = $source; Destination = $destination })
    }

    $gitRepository = Test-Path -LiteralPath (Join-Path $script:VaultPath '.git') -PathType Container
    $projectMarkers = @('package.json', 'pyproject.toml', 'Cargo.toml', 'go.mod', 'pom.xml', 'composer.json', 'Gemfile', 'mix.exs', 'build.gradle', 'build.gradle.kts', 'CMakeLists.txt')
    $projectFilePatterns = @('*.sln', '*.csproj', '*.fsproj', '*.vbproj', '*.xcodeproj')
    $isCodeProject = @($projectMarkers | Where-Object { Test-Path -LiteralPath (Join-Path $script:VaultPath $_) -PathType Leaf }).Count -gt 0
    if (-not $isCodeProject) {
        foreach ($pattern in $projectFilePatterns) {
            if (@(Get-ChildItem -LiteralPath $script:VaultPath -Force -File -Filter $pattern -ErrorAction SilentlyContinue).Count -gt 0) { $isCodeProject = $true; break }
        }
    }
    if ($isCodeProject) {
        foreach ($move in $directoryMoves.ToArray()) { $keepReasons[$move.Source] = 'top-level folder in a detected code project' }
        $directoryMoves.Clear()
    }

    $fileMoves = @{}
    $rootKeepReasons = @{}
    $rootFiles = @(Get-ChildItem -LiteralPath $script:VaultPath -Force -File)
    foreach ($file in $rootFiles) {
        if ($file.Name.StartsWith('.')) { continue }
        if ($file.FullName.Equals($batchPath, [StringComparison]::OrdinalIgnoreCase)) { continue }
        if ($keepFileCandidates -contains $file.FullName) { continue }
        if ($isCodeProject) { $rootKeepReasons[$file.Name] = 'root file in a detected code project'; continue }
        if ($gitRepository -and ($file.Name -match '^(?i:README(?:\..*)?|LICENSE(?:\..*)?|COPYING(?:\..*)?|AGENTS\.md|package\.json|package-lock\.json|pnpm-lock\.yaml|yarn\.lock|pyproject\.toml|requirements\.txt|Cargo\.toml|Cargo\.lock|go\.mod|go\.sum|pom\.xml|.*\.sln)$')) { continue }
        foreach ($value in $pluginStrings) {
            if (Test-StringMentionsTopFolder -Value $value -FolderName $file.Name) { $rootKeepReasons[$file.Name] = 'referenced by a community plugin setting'; break }
        }
        if (-not $rootKeepReasons.ContainsKey($file.Name)) {
            foreach ($value in $canvasStrings) {
                if (Test-StringMentionsTopFolder -Value $value -FolderName $file.Name) { $rootKeepReasons[$file.Name] = 'referenced by an Obsidian Canvas'; break }
            }
        }
        if (-not $rootKeepReasons.ContainsKey($file.Name)) {
            foreach ($baseText in $baseTexts) {
                if ($baseText.IndexOf($file.Name, [StringComparison]::OrdinalIgnoreCase) -ge 0) { $rootKeepReasons[$file.Name] = 'referenced by an Obsidian Base query'; break }
            }
        }
        if ($rootKeepReasons.ContainsKey($file.Name)) { continue }
        $source = $file.Name
        $destination = 'Archive/Root Files/' + $file.Name
        if (Test-Path -LiteralPath (Join-VaultPath $destination)) { Stop-Zf "Archive collision: $destination already exists. Move or rename one of the files before running the organizer." }
        $fileMoves[$source] = $destination
    }

    $homeRelative = Get-UniqueGeneratedPath -DirectoryRelative '' -BaseName 'Zero-Friction Home' -Extension '.md'
    $captureTemplateRelative = Get-UniqueGeneratedPath -DirectoryRelative '_System/Templates' -BaseName 'Zero-Friction Capture' -Extension '.md'
    $dailyTemplateRelative = Get-UniqueGeneratedPath -DirectoryRelative '_System/Templates' -BaseName 'Zero-Friction Daily Capture' -Extension '.md'
    $recentBaseRelative = Get-UniqueGeneratedPath -DirectoryRelative '_System/Views' -BaseName 'Zero-Friction Recent Notes' -Extension '.base'
    $inboxBaseRelative = Get-UniqueGeneratedPath -DirectoryRelative '_System/Views' -BaseName 'Zero-Friction Inbox' -Extension '.base'

    foreach ($managedDirectory in @('Inbox', 'Archive', 'Archive/Root Files', '_System', '_System/Templates', '_System/Attachments', '_System/Views', '_System/Migration Reports')) {
        $managedPath = Join-VaultPath $managedDirectory
        if (Test-Path -LiteralPath $managedPath -PathType Leaf) { Stop-Zf "A file blocks a required managed folder path: $managedDirectory" }
    }

    $allSourceFiles = @(Get-ChildItem -LiteralPath $script:VaultPath -Force -Recurse -File)
    $allRelativeFiles = @($allSourceFiles | ForEach-Object { Get-RelativePathZf -Root $script:VaultPath -Path $_.FullName })
    $pathLengthLimit = 240
    $estimatedBackupRoot = Join-Path $vaultParent ((Split-Path -Leaf $script:VaultPath) + '.backup-before-zero-friction.00000000-000000')
    $longPathExamples = New-Object System.Collections.Generic.List[string]
    foreach ($relative in $allRelativeFiles) {
        $mapped = Get-MappedPath -RelativePath $relative -DirectoryMoves $directoryMoves -FileMoves $fileMoves
        if ((Join-VaultPath $mapped).Length -gt $pathLengthLimit -or (Join-Path $estimatedBackupRoot $relative.Replace('/', '\')).Length -gt $pathLengthLimit) { $longPathExamples.Add($relative) }
    }
    foreach ($relative in @($homeRelative, $captureTemplateRelative, $dailyTemplateRelative, $recentBaseRelative, $inboxBaseRelative)) {
        if ((Join-VaultPath $relative).Length -gt $pathLengthLimit) { $longPathExamples.Add($relative) }
    }
    if ($longPathExamples.Count -gt 0) { Stop-Zf ('One or more paths would exceed the conservative Windows safety limit of ' + $pathLengthLimit + ' characters. Move the vault closer to the drive root and try again. Example: ' + $longPathExamples[0]) }
    $oldIndex = New-FileIndex $allRelativeFiles
    $newRelativeFiles = @($allRelativeFiles | ForEach-Object { Get-MappedPath -RelativePath $_ -DirectoryMoves $directoryMoves -FileMoves $fileMoves })
    $newIndex = New-FileIndex $newRelativeFiles
    $notes = New-Object System.Collections.Generic.List[object]
    $transformations = @{}
    foreach ($file in $allSourceFiles | Where-Object { $_.Extension -ieq '.md' }) {
        $relative = Get-RelativePathZf -Root $script:VaultPath -Path $file.FullName
        $reader = Read-Utf8TextFile $file.FullName
        $newRelative = Get-MappedPath -RelativePath $relative -DirectoryMoves $directoryMoves -FileMoves $fileMoves
        $newText = Rewrite-NoteLinks -OldSourcePath $relative -NewSourcePath $newRelative -Content $reader.Text -OldIndex $oldIndex -DirectoryMoves $directoryMoves -FileMoves $fileMoves
        $notes.Add([pscustomobject]@{ RelativePath = $relative; Text = $reader.Text })
        $transformations[$relative] = [pscustomobject]@{ Text = $newText; HasBom = $reader.HasBom; Changed = $newText -cne $reader.Text }
    }

    Write-ZfStep 3 8 'Simulating every move and validating internal links before mutation...'
    $brokenSimulation = @(Test-LinkSimulation -Notes $notes -OldIndex $oldIndex -NewIndex $newIndex -DirectoryMoves $directoryMoves -FileMoves $fileMoves -Transformations $transformations)
    if ($brokenSimulation.Count -gt 0) {
        $examples = ($brokenSimulation | Select-Object -First 5 | ForEach-Object { "$($_.Source) -> $($_.Target)" }) -join '; '
        Stop-Zf "The simulated migration would break $($brokenSimulation.Count) currently working internal link(s). No changes were made. Examples: $examples"
    }

    Write-ZfLine ''
    Write-ZfLine 'Migration plan:'
    Write-ZfLine ('  Files in vault: ' + $script:SourceManifest.Files.Count)
    $archiveDirectoryMoves = @($directoryMoves | Where-Object { $_.Destination.StartsWith('Archive/', [StringComparison]::OrdinalIgnoreCase) })
    $inboxDirectoryMoves = @($directoryMoves | Where-Object { $_.Destination.StartsWith('Inbox/', [StringComparison]::OrdinalIgnoreCase) })
    Write-ZfLine ('  Top-level category folders moved into Archive: ' + $archiveDirectoryMoves.Count)
    foreach ($move in $archiveDirectoryMoves) { Write-ZfLine ('    MOVE  ' + $move.Source + '  ->  ' + $move.Destination) }
    Write-ZfLine ('  Existing capture folders moved under Inbox: ' + $inboxDirectoryMoves.Count)
    foreach ($move in $inboxDirectoryMoves) { Write-ZfLine ('    MOVE  ' + $move.Source + '  ->  ' + $move.Destination) }
    Write-ZfLine ('  Root files moved into Archive/Root Files: ' + $fileMoves.Count)
    foreach ($path in @($fileMoves.Keys | Sort-Object)) { Write-ZfLine ('    MOVE  ' + $path + '  ->  ' + $fileMoves[$path]) }
    if ($rootKeepReasons.Count -gt 0) {
        Write-ZfLine '  Root files kept in place for safety:'
        foreach ($name in @($rootKeepReasons.Keys | Sort-Object)) { Write-ZfLine ('    KEEP  ' + $name + '  (' + $rootKeepReasons[$name] + ')') }
    }
    Write-ZfLine '  Top-level folders kept in place:'
    foreach ($name in @($keepReasons.Keys | Sort-Object)) {
        if (Test-Path -LiteralPath (Join-Path $script:VaultPath $name) -PathType Container) { Write-ZfLine ('    KEEP  ' + $name + '  (' + $keepReasons[$name] + ')') }
    }
    Write-ZfLine '  New managed folders: Inbox, Archive, _System'
    Write-ZfLine ('  Home note: ' + $homeRelative)
    Write-ZfLine '  New-note hotkey: Ctrl+N on Windows/Linux, Cmd+N on macOS'
    Write-ZfLine '  Existing user file and folder names are preserved exactly; only tool-created names are English.'
    Write-ZfLine ''

    if ($dryRun) {
        Write-ZfLine 'DRY RUN PASSED: no files were changed and no backup was created.'
        return 0
    }
    if (-not $assumeYes) {
        $confirmation = Read-Host 'Type MIGRATE to create the verified backup and apply this exact plan'
        if ($confirmation -cne 'MIGRATE') { Write-ZfLine 'Cancelled. No files were changed and no backup was created.'; return 3 }
    }

    Write-ZfStep 4 8 'Creating a full sibling backup and verifying every path, byte count, SHA-256 hash, and empty directory...'
    $timestamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    $vaultName = Split-Path -Leaf $script:VaultPath
    $script:BackupPath = Get-UniqueSiblingDirectoryPath -Parent $vaultParent -BaseName ($vaultName + '.backup-before-zero-friction.' + $timestamp)
    $null = Invoke-VerifiedBackup -VaultPath $script:VaultPath -BackupPath $script:BackupPath
    Write-ZfLine ('Verified backup: ' + $script:BackupPath)
    $preMutationManifest = Get-TreeManifest $script:VaultPath
    $preMutationComparison = Compare-TreeManifests -Expected $script:SourceManifest -Actual $preMutationManifest
    if (-not $preMutationComparison.IsEqual) { Stop-Zf 'The vault changed while the backup was being created. Pause sync tools and run the organizer again. The vault was not migrated.' }

    Write-ZfStep 5 8 'Applying the prevalidated file and folder moves...'
    $script:MutationStarted = $true
    foreach ($relative in @('Inbox', 'Archive', 'Archive/Root Files', '_System', '_System/Templates', '_System/Attachments', '_System/Views', '_System/Migration Reports')) {
        [IO.Directory]::CreateDirectory((Join-VaultPath $relative)) | Out-Null
    }
    $moveCounter = 0
    foreach ($move in $directoryMoves) {
        [IO.Directory]::Move((Join-VaultPath $move.Source), (Join-VaultPath $move.Destination))
        $moveCounter++
        if ($script:TestFailureStage -eq 'AfterFirstMove' -and $moveCounter -eq 1) { throw 'Injected test failure after first move.' }
    }
    foreach ($source in @($fileMoves.Keys)) {
        [IO.File]::Move((Join-VaultPath $source), (Join-VaultPath $fileMoves[$source]))
    }
    foreach ($relative in $transformations.Keys) {
        $transformation = $transformations[$relative]
        if (-not $transformation.Changed) { continue }
        $newRelative = Get-MappedPath -RelativePath $relative -DirectoryMoves $directoryMoves -FileMoves $fileMoves
        Write-Utf8PreservingBom -Path (Join-VaultPath $newRelative) -Text $transformation.Text -HasBom $transformation.HasBom
    }

    Write-ZfStep 6 8 'Creating the English capture system and updating Obsidian settings...'
    $captureTemplate = @'
---
created: "{{date:YYYY-MM-DD}}"
---

'@
    $dailyTemplate = @'
---
created: "{{date:YYYY-MM-DD}}"
---

'@
    $recentBaseName = [IO.Path]::GetFileName($recentBaseRelative)
    $inboxBaseName = [IO.Path]::GetFileName($inboxBaseRelative)
    $recentBase = @'
filters:
  and:
    - 'file.ext == "md"'
    - 'file.folder != "_System/Templates"'
properties:
  file.name:
    displayName: Note
  file.mtime:
    displayName: Last modified
  file.folder:
    displayName: Location
views:
  - type: table
    name: Recent Notes
    order:
      - file.name
      - file.mtime
      - file.folder
    sort:
      - property: file.mtime
        direction: DESC
    limit: 30
'@
    $inboxBase = @'
filters:
  and:
    - 'file.ext == "md"'
    - 'file.inFolder("Inbox")'
properties:
  file.name:
    displayName: Note
  file.mtime:
    displayName: Last modified
views:
  - type: table
    name: Inbox
    order:
      - file.name
      - file.mtime
    sort:
      - property: file.mtime
        direction: DESC
'@
    $homeContent = @"
# Zero-Friction Home

## Capture

Press **Ctrl+N** on Windows/Linux or **Cmd+N** on macOS. Write, then close the note.

The note is created automatically in ``Inbox`` with a timestamp name such as ``2026-08-12 204500``. You do not need to choose a folder, title, tag, type, or project first.

If you do not know where something belongs, leave it in ``Inbox``. **Inbox never has to be emptied.**

## Find

Use **Ctrl+O** / **Cmd+O** when you remember part of a title. Use global search when you remember a word from the content.

### Recent notes

![[${recentBaseRelative}]]

### Inbox

![[${inboxBaseRelative}]]

## Optional later actions

- Rename a note only when a useful title becomes obvious.
- Type ``[[`` to connect a note to as many contexts as needed.
- Add a property only when a specific view requires it. No property is mandatory.

## Structure

- ``Inbox``: every manual capture and daily note.
- ``Archive``: previous category folders and former root files. It does not need maintenance.
- ``_System``: templates, attachments, views, and migration reports.
- Automatically detected structured collections and integrations stay at the top level.
"@
    Write-Utf8NoBom -Path (Join-VaultPath $captureTemplateRelative) -Text $captureTemplate
    Write-Utf8NoBom -Path (Join-VaultPath $dailyTemplateRelative) -Text $dailyTemplate
    Write-Utf8NoBom -Path (Join-VaultPath $recentBaseRelative) -Text $recentBase
    Write-Utf8NoBom -Path (Join-VaultPath $inboxBaseRelative) -Text $inboxBase
    Write-Utf8NoBom -Path (Join-VaultPath $homeRelative) -Text $homeContent

    $obsidianPath = Join-Path $script:VaultPath '.obsidian'
    foreach ($configFile in @(Get-ChildItem -LiteralPath $obsidianPath -Force -File -Filter '*.json')) {
        try {
            $config = Read-JsonFile -Path $configFile.FullName -DefaultValue $null
            if ($null -ne $config) {
                $config = Convert-ConfigPaths -Value $config -DirectoryMoves $directoryMoves -FileMoves $fileMoves
                Write-JsonFile -Path $configFile.FullName -Value $config
            }
        }
        catch { Stop-Zf "Could not safely update Obsidian configuration paths in $($configFile.Name): $($_.Exception.Message)" }
    }

    $appPath = Join-Path $obsidianPath 'app.json'
    $app = Read-JsonFile -Path $appPath -DefaultValue ([pscustomobject]@{})
    Set-ObjectProperty $app 'newFileLocation' 'folder'
    Set-ObjectProperty $app 'newFileFolderPath' 'Inbox'
    Set-ObjectProperty $app 'attachmentFolderPath' '_System/Attachments'
    Set-ObjectProperty $app 'alwaysUpdateLinks' $true
    Write-JsonFile $appPath $app

    Set-CorePluginEnabled -ConfigPath (Join-Path $obsidianPath 'core-plugins.json') -PluginIds @('daily-notes', 'templates', 'zk-prefixer', 'bases')

    $captureTemplateWithoutExtension = $captureTemplateRelative.Substring(0, $captureTemplateRelative.Length - 3)
    $dailyTemplateWithoutExtension = $dailyTemplateRelative.Substring(0, $dailyTemplateRelative.Length - 3)
    Write-JsonFile -Path (Join-Path $obsidianPath 'zk-prefixer.json') -Value ([pscustomobject]@{ format = 'YYYY-MM-DD HHmmss'; folder = 'Inbox'; template = $captureTemplateWithoutExtension })
    Write-JsonFile -Path (Join-Path $obsidianPath 'daily-notes.json') -Value ([pscustomobject]@{ format = 'YYYY-MM-DD'; folder = 'Inbox'; template = $dailyTemplateWithoutExtension })
    Write-JsonFile -Path (Join-Path $obsidianPath 'templates.json') -Value ([pscustomobject]@{ folder = '_System/Templates'; dateFormat = 'YYYY-MM-DD'; timeFormat = 'HH:mm' })

    $hotkeysPath = Join-Path $obsidianPath 'hotkeys.json'
    $hotkeys = Read-JsonFile -Path $hotkeysPath -DefaultValue ([pscustomobject]@{})
    foreach ($property in @($hotkeys.PSObject.Properties)) {
        $bindings = @($property.Value)
        $filtered = @($bindings | Where-Object {
            $binding = $_
            if ($null -eq $binding -or -not ($binding -is [pscustomobject]) -or -not ($binding.PSObject.Properties.Name -contains 'key')) { return $true }
            $modifiers = @()
            if ($binding.PSObject.Properties.Name -contains 'modifiers') { $modifiers = @($binding.modifiers) }
            return -not ($binding.key -eq 'N' -and $modifiers -contains 'Mod')
        })
        $property.Value = $filtered
    }
    Set-ObjectProperty -Object $hotkeys -Name 'file-explorer:new-file' -Value ([object[]]@())
    Set-ObjectProperty -Object $hotkeys -Name 'file-explorer:new-file-in-current-tab' -Value ([object[]]@())
    Set-ObjectProperty -Object $hotkeys -Name 'zk-prefixer' -Value ([object[]]@([pscustomobject]@{ modifiers = @('Mod'); key = 'N' }))
    Write-JsonFile $hotkeysPath $hotkeys

    $workspacePath = Join-Path $obsidianPath 'workspace.json'
    if (Test-Path -LiteralPath $workspacePath -PathType Leaf) {
        $workspace = Read-JsonFile -Path $workspacePath -DefaultValue $null
        if ($null -ne $workspace) {
            $null = Set-FirstMarkdownLeafToHome -Node $workspace -HomePath $homeRelative
            if ($workspace.PSObject.Properties.Name -contains 'lastOpenFiles') {
                $existing = @($workspace.lastOpenFiles | Where-Object { $_ -is [string] -and (Test-Path -LiteralPath (Join-VaultPath $_)) })
                $workspace.lastOpenFiles = @($homeRelative) + @($existing | Where-Object { $_ -ne $homeRelative } | Select-Object -Unique)
            }
            Write-JsonFile $workspacePath $workspace
        }
    }
    if ($script:TestFailureStage -eq 'AfterConfig') { throw 'Injected test failure after configuration.' }

    Write-ZfStep 7 8 'Verifying original-file preservation, generated files, JSON, settings, and every previously working internal link...'
    $expectedOriginals = @{}
    foreach ($oldPath in $script:SourceManifest.Files.Keys) {
        if ($oldPath -match '^\.obsidian/[^/]+\.json$') { continue }
        $newPath = Get-MappedPath -RelativePath $oldPath -DirectoryMoves $directoryMoves -FileMoves $fileMoves
        if ($transformations.ContainsKey($oldPath) -and $transformations[$oldPath].Changed) {
            $bytes = Get-Utf8Bytes -Text $transformations[$oldPath].Text -HasBom $transformations[$oldPath].HasBom
            $expectedOriginals[$newPath] = [pscustomobject]@{ Length = [int64]$bytes.Length; Hash = Get-Sha256ForBytes $bytes }
        }
        else {
            $expectedOriginals[$newPath] = $script:SourceManifest.Files[$oldPath]
        }
    }
    $missingOriginals = New-Object System.Collections.Generic.List[string]
    $changedOriginals = New-Object System.Collections.Generic.List[string]
    foreach ($path in $expectedOriginals.Keys) {
        $full = Join-VaultPath $path
        if (-not (Test-Path -LiteralPath $full -PathType Leaf)) { $missingOriginals.Add($path); continue }
        $item = Get-Item -LiteralPath $full
        $hash = Get-Sha256ForFile $full
        if ($item.Length -ne $expectedOriginals[$path].Length -or $hash -ne $expectedOriginals[$path].Hash) { $changedOriginals.Add($path) }
    }
    if ($missingOriginals.Count -gt 0 -or $changedOriginals.Count -gt 0) {
        Stop-Zf "Original-file verification failed. Missing: $($missingOriginals.Count); unexpectedly changed: $($changedOriginals.Count)."
    }
    $missingOriginalDirectories = New-Object System.Collections.Generic.List[string]
    foreach ($oldDirectory in $script:SourceManifest.Directories) {
        $newDirectory = Get-MappedPath -RelativePath $oldDirectory -DirectoryMoves $directoryMoves -FileMoves $fileMoves
        if (-not (Test-Path -LiteralPath (Join-VaultPath $newDirectory) -PathType Container)) { $missingOriginalDirectories.Add($newDirectory) }
    }
    if ($missingOriginalDirectories.Count -gt 0) { Stop-Zf "Original-directory verification failed. Missing directories: $($missingOriginalDirectories.Count)." }
    foreach ($path in @($homeRelative, $captureTemplateRelative, $dailyTemplateRelative, $recentBaseRelative, $inboxBaseRelative)) {
        if (-not (Test-Path -LiteralPath (Join-VaultPath $path) -PathType Leaf)) { Stop-Zf "Managed file was not created: $path" }
    }
    $invalidJson = New-Object System.Collections.Generic.List[string]
    foreach ($jsonFile in @(Get-ChildItem -LiteralPath $obsidianPath -Force -Recurse -File -Filter '*.json')) {
        try { $null = [IO.File]::ReadAllText($jsonFile.FullName) | ConvertFrom-Json }
        catch { $invalidJson.Add((Get-RelativePathZf -Root $script:VaultPath -Path $jsonFile.FullName)) }
    }
    if ($invalidJson.Count -gt 0) { Stop-Zf ('Invalid JSON after migration: ' + ($invalidJson -join ', ')) }

    $finalFiles = @(Get-ChildItem -LiteralPath $script:VaultPath -Force -Recurse -File)
    $finalRelativeFiles = @($finalFiles | ForEach-Object { Get-RelativePathZf -Root $script:VaultPath -Path $_.FullName })
    $finalIndex = New-FileIndex $finalRelativeFiles
    $brokenFinalLinks = New-Object System.Collections.Generic.List[string]
    foreach ($note in $notes) {
        $oldRecords = @(Get-LinkRecords -SourcePath $note.RelativePath -Content $note.Text -Index $oldIndex)
        $newSource = Get-MappedPath -RelativePath $note.RelativePath -DirectoryMoves $directoryMoves -FileMoves $fileMoves
        $newReader = Read-Utf8TextFile (Join-VaultPath $newSource)
        $newRecords = @(Get-LinkRecords -SourcePath $newSource -Content $newReader.Text -Index $finalIndex)
        foreach ($oldRecord in $oldRecords) {
            if ($oldRecord.ResolvedCount -ne 1) { continue }
            $newRecord = $newRecords | Where-Object { $_.Type -eq $oldRecord.Type -and $_.Ordinal -eq $oldRecord.Ordinal } | Select-Object -First 1
            $expectedTarget = Get-MappedPath -RelativePath $oldRecord.ResolvedPath -DirectoryMoves $directoryMoves -FileMoves $fileMoves
            if ($null -eq $newRecord -or $newRecord.ResolvedCount -ne 1 -or -not $newRecord.ResolvedPath.Equals($expectedTarget, [StringComparison]::OrdinalIgnoreCase)) {
                $brokenFinalLinks.Add("$newSource -> $($oldRecord.Raw)")
            }
        }
    }
    if ($brokenFinalLinks.Count -gt 0) { Stop-Zf "Final validation found $($brokenFinalLinks.Count) broken previously working internal link(s)." }

    $finalApp = Read-JsonFile $appPath $null
    $finalZk = Read-JsonFile (Join-Path $obsidianPath 'zk-prefixer.json') $null
    $finalDaily = Read-JsonFile (Join-Path $obsidianPath 'daily-notes.json') $null
    $finalTemplates = Read-JsonFile (Join-Path $obsidianPath 'templates.json') $null
    if ($finalApp.newFileFolderPath -ne 'Inbox' -or $finalApp.attachmentFolderPath -ne '_System/Attachments' -or -not $finalApp.alwaysUpdateLinks) { Stop-Zf 'Final app settings verification failed.' }
    if ($finalZk.folder -ne 'Inbox' -or $finalZk.format -ne 'YYYY-MM-DD HHmmss') { Stop-Zf 'Unique-note settings verification failed.' }
    if ($finalDaily.folder -ne 'Inbox' -or $finalTemplates.folder -ne '_System/Templates') { Stop-Zf 'Daily-note or template settings verification failed.' }

    Write-ZfStep 8 8 'Writing the migration report and idempotent state record...'
    $reportRelative = '_System/Migration Reports/Zero-Friction Migration ' + $timestamp + '.txt'
    $report = @"
$script:ToolName $script:ToolVersion
Completed: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')
Vault: $script:VaultPath
Verified backup: $script:BackupPath

Original files verified: $($expectedOriginals.Count)
Original files missing: 0
Original files unexpectedly changed: 0
Original directories missing: 0
Previously working internal links broken: 0
Invalid JSON files: 0
Top-level category folders moved to Archive: $($archiveDirectoryMoves.Count)
Existing capture folders moved under Inbox: $($inboxDirectoryMoves.Count)
Root files moved to Archive/Root Files: $($fileMoves.Count)

New note folder: Inbox
Attachment folder: _System/Attachments
Unique note format: YYYY-MM-DD HHmmss
Home note: $homeRelative
Capture template: $captureTemplateRelative
Daily template: $dailyTemplateRelative
Recent notes base: $recentBaseRelative
Inbox base: $inboxBaseRelative
"@
    Write-Utf8NoBom -Path (Join-VaultPath $reportRelative) -Text $report
    $backupManifestLines = @($script:SourceManifest.Directories | Sort-Object | ForEach-Object { 'D|' + $_ }) + @($script:SourceManifest.Files.Keys | Sort-Object | ForEach-Object { 'F|' + $_ + '|' + $script:SourceManifest.Files[$_].Length + '|' + $script:SourceManifest.Files[$_].Hash })
    $backupManifestText = $backupManifestLines -join "`n"
    $backupManifestHash = Get-Sha256ForBytes ([Text.UTF8Encoding]::new($false).GetBytes($backupManifestText))
    $state = [pscustomobject]@{
        tool = $script:ToolName
        version = $script:ToolVersion
        completed = (Get-Date).ToString('o')
        backup = $script:BackupPath
        sourceFileCount = $script:SourceManifest.Files.Count
        sourceDirectoryCount = $script:SourceManifest.Directories.Count
        backupManifestHash = $backupManifestHash
        originalFileCount = $expectedOriginals.Count
        home = $homeRelative
        captureTemplate = $captureTemplateRelative
        dailyTemplate = $dailyTemplateRelative
        recentNotesBase = $recentBaseRelative
        inboxBase = $inboxBaseRelative
        report = $reportRelative
    }
    Write-JsonFile -Path $statePath -Value $state
    $script:MutationStarted = $false

    Write-ZfLine ''
    Write-ZfLine 'MIGRATION VERIFIED SUCCESSFULLY'
    Write-ZfLine ('  Original files preserved and verified: ' + $expectedOriginals.Count)
    Write-ZfLine '  Previously working internal links broken: 0'
    Write-ZfLine '  Invalid Obsidian JSON files: 0'
    Write-ZfLine ('  Verified backup: ' + $script:BackupPath)
    Write-ZfLine ('  Open this note after restarting Obsidian: ' + $homeRelative)
    Write-ZfLine '  Capture from now on: Ctrl+N (Windows/Linux) or Cmd+N (macOS).'
    return 0
}

if ($env:ZF_TEST_IMPORT_ONLY -eq '1') {
    return
}
else {
    try {
        $exitCode = Main
        exit $exitCode
    }
    catch {
        $message = $_.Exception.Message
        Write-Host ''
        Write-Host ('ERROR: ' + $message) -ForegroundColor Red
        if (-not [string]::IsNullOrWhiteSpace($_.ScriptStackTrace)) { Write-Host ('DETAIL: ' + $_.ScriptStackTrace) -ForegroundColor DarkRed }
        $rolledBack = Invoke-AutomaticRollback
        if ($rolledBack) { exit 2 }
        exit 1
    }
}

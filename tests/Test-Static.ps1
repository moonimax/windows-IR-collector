#Requires -Version 5.1
<# Parse sources without running collection. PS7 parser is syntax evidence only, not Windows 5.1 validation. #>
[CmdletBinding()]
param([string]$RepoRoot = (Split-Path -Parent $PSScriptRoot), [switch]$CompatibilityAnalyzer)
$ErrorActionPreference = 'Stop'
$failures = New-Object System.Collections.Generic.List[string]
$sources = @(Get-ChildItem -LiteralPath $RepoRoot -Recurse -File | Where-Object {
    $_.Extension -in '.ps1', '.psm1' -and $_.FullName -notmatch '[\\/]\.runtime[\\/]|[\\/]\.work[\\/]'
})
foreach ($source in $sources) {
    $bytes = [IO.File]::ReadAllBytes($source.FullName)
    if ($bytes.Length -lt 3 -or $bytes[0] -ne 239 -or $bytes[1] -ne 187 -or $bytes[2] -ne 191) { $failures.Add('Missing UTF-8 BOM: '+$source.Name) }
    if ([IO.File]::ReadAllText($source.FullName) -match '(?<!\r)\n') { $failures.Add('Non-CRLF source: '+$source.Name) }
    $tokens = $null; $parseErrors = $null
    $ast = [Management.Automation.Language.Parser]::ParseFile($source.FullName, [ref]$tokens, [ref]$parseErrors)
    foreach ($e in $parseErrors) { $failures.Add(('{0}:{1}: {2}' -f $source.Name, $e.Extent.StartLineNumber, $e.Message)) }
    foreach ($node in @($ast.FindAll({ param($n)
        (($n -is [Management.Automation.Language.TypeExpressionAst] -or $n -is [Management.Automation.Language.TypeConstraintAst]) -and $n.TypeName.FullName -eq 'ulong') -or
        $n.GetType().Name -in 'TernaryExpressionAst', 'PipelineChainAst' -or
        ($n -is [Management.Automation.Language.BinaryExpressionAst] -and [string]$n.Operator -eq 'QuestionQuestion')
    }, $true))) { $failures.Add(('PS5.1 incompatible AST: {0}:{1}' -f $source.Name, $node.Extent.StartLineNumber)) }
}
foreach ($file in @(Get-ChildItem -LiteralPath (Join-Path $RepoRoot 'config') -Filter '*.json')) {
    $bytes = [IO.File]::ReadAllBytes($file.FullName)
    if ($bytes.Length -ge 3 -and $bytes[0] -eq 239 -and $bytes[1] -eq 187 -and $bytes[2] -eq 191) { $failures.Add('JSON must not have BOM: '+$file.Name) }
    [void]([IO.File]::ReadAllText($file.FullName) | ConvertFrom-Json -ErrorAction Stop)
}
if ($CompatibilityAnalyzer) {
    Import-Module PSScriptAnalyzer -ErrorAction Stop
    # Legacy trace generators use provider-dynamic Registry parameters absent from the static catalog.
    # Keep parsing them above; compatibility analysis covers collector + top-level test scripts.
    $analysisSources = @($sources | Where-Object { $_.FullName -notmatch '[\\/]tests[\\/]artifacts[\\/]' })
    $findings = @($analysisSources | ForEach-Object { Invoke-ScriptAnalyzer -Path $_.FullName -Settings (Join-Path $PSScriptRoot 'PSScriptAnalyzerSettings.psd1') })
    foreach ($finding in $findings) { $failures.Add(('{0}:{1}: {2}: {3}' -f $finding.ScriptName,$finding.Line,$finding.RuleName,$finding.Message)) }
    "PSScriptAnalyzer compatibility proxy: $($findings.Count) findings (Windows 17763 / Desktop 5.1 catalog; not target-VM validation)."
}
if ($failures.Count) { throw ($failures -join "`n") }
"PASS: $($sources.Count) PowerShell files parsed; JSON valid; encoding valid; no detected PS7-only AST. Parser=$($PSVersionTable.PSVersion)"

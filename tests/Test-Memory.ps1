#Requires -Version 5.1
# Synthetic output files and a fake approved tool. No driver or physical memory access.
[CmdletBinding()]
param()

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent $PSScriptRoot
$work = Join-Path ([IO.Path]::GetTempPath()) ('ir-memory-' + [guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($work)

function Assert-Equal {
    param($Actual, $Expected, [string]$Message)
    if ($Actual -cne $Expected) {
        throw ('{0}. Expected [{1}], received [{2}].' -f $Message, $Expected, $Actual)
    }
}

try {
    foreach ($module in 'Log', 'Tools', 'Common') {
        Import-Module (Join-Path $repo "lib\$module.psm1") -Force -DisableNameChecking
    }
    . (Join-Path $repo 'modules\30_Memory.ps1')
    . (Join-Path $repo 'modules\80_Report.ps1')

    function Get-IRPhysicalMemorySize { return [long]48 }

    function Get-IRTool {
        param([string]$Role)
        Assert-Equal $Role 'MemoryAcquisition' 'Memory tool role'
        [pscustomobject]@{ Name = 'WinPmem'; Version = 'fixture'; Registered = $case.Name -ne 'unregistered-tool'; Method = 'WinPmem'; SuccessExitCode = 1 }
    }

    function Test-IRMemoryOutputVolume {
        param([string]$OutputDir, [long]$RequiredBytes)
        Assert-Equal ($RequiredBytes -gt 48) $true 'Volume check requests margin above physical RAM'
        [pscustomobject]@{ CanWrite = $case.Name -ne 'volume-full'; Reason = 'Fixture volume capacity' }
    }

    function Invoke-IRTool {
        param([string]$Role, [hashtable]$Parameters, [int]$TimeoutSeconds)
        Assert-Equal $Role 'MemoryAcquisition' 'Invoked tool role'
        Assert-Equal $TimeoutSeconds 12 'Passed timeout'
        $script:toolCalled = $true

        $initialMeta = Get-Content -Raw -LiteralPath (Join-Path (Split-Path $Parameters.Output -Parent) 'memory_meta.json') | ConvertFrom-Json
        Assert-Equal $initialMeta.Completed $false 'Initial metadata completion before tool execution'
        if ($case.Size -ge 0) {
            [IO.File]::WriteAllBytes($Parameters.Output, [byte[]]::new($case.Size))
        }

        [pscustomobject]@{
            Executed      = $case.Name -ne 'missing-tool'
            ExitCode      = $case.ExitCode
            ErrorCode     = $case.ErrorCode
            TimedOut      = $case.Name -eq 'timeout'
            StartTime_UTC = '2026-12-10T00:00:00.000Z'
            EndTime_UTC   = '2026-12-10T00:00:01.000Z'
            Message       = 'Fixture tool result'
            StdOut        = $case.StdOut
            StdErr        = $case.StdErr
        }
    }

    $header = '2 memory ranges:'
    $ranges = "Start 0x0 - Length 0x10`r`nStart 0x40 - Length 0x20"
    $toolOutput = "$header`r`n$ranges"
    $defaults = @{
        Size = 96; ExitCode = 1; ErrorCode = ''; StdOut = $toolOutput; StdErr = ''
        Status = 'PARTIAL'; Evidence = 'REVIEW'; Acquired = 'PARTIAL'
    }
    $fixtures = @(
        @{ Name = 'complete'; Status = 'SUCCESS'; Evidence = 'COLLECTED'; Acquired = 'SUCCESS' }
        @{ Name = 'read-error'; StdErr = 'Failed to Read memory.' }
        @{ Name = 'mismatched-range-count'; StdOut = "3 memory ranges:`n$ranges" }
        @{ Name = 'missing-range-count'; StdOut = $ranges }
        @{ Name = 'overlapping-ranges'; StdOut = "$header`nStart 0x0 - Length 0x50`nStart 0x40 - Length 0x20" }
        @{ Name = 'oversized'; Size = 97 }
        @{ Name = 'truncated'; Size = 95 }
        @{ Name = 'zero-size'; Size = 0; Status = 'FAILED'; Evidence = 'MISSING'; Acquired = '' }
        @{ Name = 'no-file'; Size = -1; Status = 'FAILED'; Evidence = 'MISSING'; Acquired = '' }
        @{ Name = 'timeout'; ErrorCode = 'QueryFailed' }
        @{ Name = 'unexpected-exit-zero'; ExitCode = 0; ErrorCode = 'QueryFailed' }
        @{ Name = 'unexpected-exit-two'; ExitCode = 2; ErrorCode = 'QueryFailed' }
        @{ Name = 'missing-tool'; Size = -1; ExitCode = $null; ErrorCode = 'QueryFailed'; Status = 'FAILED'; Evidence = 'MISSING'; Acquired = '' }
        @{ Name = 'unregistered-tool'; Size = -1; Status = 'UNSUPPORTED'; Evidence = 'MISSING'; Acquired = '' }
        @{ Name = 'volume-full'; Size = -1; Status = 'FAILED'; Evidence = 'MISSING'; Acquired = '' }
    )

    foreach ($profile in 'PC', 'DC') {
        $config = Get-IRConfig -Name Collect -RepoRoot $repo -Profile $profile
        $conditions = @($config.EvidenceConditions | Where-Object Name -eq 'physical_memory_image')
        Assert-Equal $conditions.Count 1 "$profile physical memory condition count"
        Assert-Equal $conditions[0].Kind 'File' "$profile physical memory evidence kind"
        Assert-Equal $conditions[0].Required $true "$profile physical memory requirement"

        foreach ($fixture in $fixtures) {
            $case = $defaults.Clone()
            foreach ($key in $fixture.Keys) { $case[$key] = $fixture[$key] }
            $label = "$profile/$($case.Name)"

            $context = New-IRContext -OutputPath $work -CaseId "$profile-$($case.Name)" -RepoRoot $repo -CollectionProfile $profile -Config $config
            $script:toolCalled = $false
            Invoke-IRMemory -TimeoutSeconds 12
            Assert-Equal $script:toolCalled ($case.Name -notin 'unregistered-tool', 'volume-full') "$label tool invocation"

            $log = @(Import-Csv -LiteralPath (Join-Path $context.OutputRoot '80_report\collection_log.csv') |
                Where-Object ItemId -eq 'FR-03')
            Assert-Equal $log.Count 1 "$label FR-03 collection record count"
            Assert-Equal $log[0].Status $case.Status ("$label FR-03 status. Reason: " + $log[0].Reason)

            $meta = Get-Content -Raw -LiteralPath (Join-Path $context.OutputRoot '30_memory\memory_meta.json') | ConvertFrom-Json
            Assert-Equal $meta.Completed ($case.Status -eq 'SUCCESS') "$label metadata completion"
            Assert-Equal $meta.FileSizeBytes ([Math]::Max(0, $case.Size)) "$label metadata size"
            Assert-Equal $meta.PhysicalMemoryBytes 48 "$label physical RAM size"
            Assert-Equal $meta.OutputFile 'memory.raw' "$label metadata filename"
            $rawImage = Join-Path $context.OutputRoot '30_memory\memory.raw'
            Assert-Equal (Test-Path -LiteralPath $rawImage -PathType Leaf) ($case.Size -ge 0) "$label image presence"
            if ($case.Size -ge 0) {
                Assert-Equal (Get-Item -LiteralPath $rawImage).Length $case.Size "$label image byte count"
            }

            $acquisition = @(Import-Csv -LiteralPath (Join-Path $context.OutputRoot '80_report\acquisition.csv'))
            if ($case.Acquired) {
                Assert-Equal $acquisition.Count 1 "$label acquisition count"
                Assert-Equal $acquisition[0].Status $case.Acquired "$label acquisition status"
                Assert-Equal $acquisition[0].OutputFile '30_memory\memory.raw' "$label recorded image path"
            }
            else {
                Assert-Equal $acquisition.Count 0 "$label acquisition count"
            }

            $toolOutputPath = Join-Path $context.OutputRoot '30_memory\winpmem_output.json'
            $hasToolOutput = $case.Name -notin 'missing-tool', 'unregistered-tool', 'volume-full'
            Assert-Equal (Test-Path -LiteralPath $toolOutputPath -PathType Leaf) $hasToolOutput "$label tool output presence"
            if ($hasToolOutput) {
                $saved = Get-Content -Raw -LiteralPath $toolOutputPath | ConvertFrom-Json
                Assert-Equal $saved.ExitCode $case.ExitCode "$label diagnostic exit code"
                Assert-Equal $saved.TimedOut ($case.Name -eq 'timeout') "$label diagnostic timeout flag"
                Assert-Equal $saved.StdOut $case.StdOut "$label diagnostic stdout"
                Assert-Equal $saved.StdErr $case.StdErr "$label diagnostic stderr"
            }

            $evidence = @(Get-IREvidenceConditionResult $context $log |
                Where-Object Requirement -eq 'physical_memory_image')
            Assert-Equal $evidence.Count 1 "$label reported memory evidence count"
            Assert-Equal $evidence[0].Required $true "$label required evidence reporting"
            Assert-Equal $evidence[0].Status $case.Evidence "$label required evidence status"

            # A separately acquired artifact lets the report distinguish PARTIAL from FAILED.
            [void](Export-IRText -RelativePath '10_volatile\fixture.txt' -Text 'fixture')
            $other = [pscustomobject]@{ ItemId = 'FR-02'; Status = 'SUCCESS'; OutputFile = '10_volatile\fixture.txt'; RecordCount = 1 }
            $context.RequiredEvidence = $evidence
            $expectedRun = if ($case.Status -eq 'SUCCESS') { 'COMPLETE' } else { 'PARTIAL' }
            Assert-Equal (Get-IRCollectionState $context ($log + $other)) $expectedRun "$label overall state"
            if ($case.Name -eq 'complete') {
                Export-IREvidenceHash -Context $context
                $manifest = Import-Csv -LiteralPath (Join-Path $context.OutputRoot '80_report\evidence_hashes.csv')
                $imageHash = @($manifest | Where-Object OutputFile -eq '30_memory\memory.raw')
                Assert-Equal $imageHash.Count 1 "$label manifest image count"
                Assert-Equal $imageHash[0].SHA256 (Get-FileHash -LiteralPath $rawImage).Hash "$label image SHA-256"
            }
        }
    }

    "PASS: $($fixtures.Count) simulated WinPmem cases for both PC and DC on PowerShell $($PSVersionTable.PSVersion)."
}
finally {
    Remove-Item -LiteralPath $work -Recurse -Force
}

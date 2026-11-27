#Requires -Version 5.1
<#
.SYNOPSIS
    Removes the per-user "Open in DSH" Explorer verb and the VBScript intake
    helper installed by tools/install-menu.ps1.

.DESCRIPTION
    Windows PowerShell 5.1 compatible. HKCU only, no administrator rights.

    Reads <HelperDir>\helper.json (when present) and deletes every recorded
    verb key - both the Directory (folder) and Directory\Background (folder
    background) scope - plus the KeyName passed on the command line, then
    removes open-in-dsh.vbs, helper.json and the helper directory if it is
    empty. The queue directory and every queued *.path file are left untouched.

    Idempotent: missing keys and missing files are success. Stdout is exactly
    one JSON line:
      {"removed":true,"keys":["..."]}
      {"removed":false,"error":"..."}                          (exit code 1)

.PARAMETER HelperDir
    Directory that contains open-in-dsh.vbs and helper.json.

.PARAMETER KeyName
    Verb key name to remove when helper.json is absent or unreadable.

.EXAMPLE
    powershell -NoProfile -NonInteractive -ExecutionPolicy Bypass -File remove-menu.ps1 `
      -HelperDir "C:\Users\x\.dsh\workspace-intake\bin" -KeyName "DSH.OpenInDsh"
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$HelperDir,
    [string]$KeyName = 'DSH.OpenInDsh'
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$WarningPreference = 'SilentlyContinue'
$VerbosePreference = 'SilentlyContinue'
$DebugPreference = 'SilentlyContinue'

try {
    [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false)
} catch {
    # Write-JsonLine below does not depend on the console code page.
}

function Write-JsonLine {
    param([string]$Json)
    $line = $Json + "`n"
    try {
        $bytes = (New-Object System.Text.UTF8Encoding($false)).GetBytes($line)
        $stdout = [Console]::OpenStandardOutput()
        $stdout.Write($bytes, 0, $bytes.Length)
        $stdout.Flush()
    } catch {
        [Console]::Out.WriteLine($Json)
    }
}

function Read-HelperMarker {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $null }
    try {
        $bytes = [IO.File]::ReadAllBytes($Path)
        $offset = 0
        if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) {
            $offset = 3
        }
        $text = [Text.Encoding]::UTF8.GetString($bytes, $offset, $bytes.Length - $offset)
        return (ConvertFrom-Json $text)
    } catch {
        return $null
    }
}

function Remove-VerbKey {
    param([string]$Path)
    if (Test-Path -LiteralPath $Path) {
        Remove-Item -LiteralPath $Path -Recurse -Force -ErrorAction SilentlyContinue
    }
}

try {
    if ([string]::IsNullOrEmpty($HelperDir)) { throw 'HelperDir must not be empty' }
    $helperDirFull = [IO.Path]::GetFullPath($HelperDir)
    $markerPath = Join-Path $helperDirFull 'helper.json'

    # helper.json is authoritative for the KeyName that was actually installed;
    # the -KeyName argument is the fallback and is also cleaned so an install
    # whose marker was lost can still be removed.
    $targetNames = New-Object System.Collections.Generic.List[string]
    $recordedKey = ''
    $marker = Read-HelperMarker -Path $markerPath
    if ($null -ne $marker) {
        $keyProperty = $marker.PSObject.Properties['keyName']
        if ($null -ne $keyProperty -and $null -ne $keyProperty.Value) {
            $recordedKey = ([string]$keyProperty.Value).Trim()
        }
    }
    if (-not [string]::IsNullOrEmpty($recordedKey)) { $targetNames.Add($recordedKey) }
    $fallbackKey = $KeyName.Trim()
    if (-not [string]::IsNullOrEmpty($fallbackKey) -and -not $targetNames.Contains($fallbackKey)) {
        $targetNames.Add($fallbackKey)
    }

    $removedKeys = @()
    foreach ($name in $targetNames) {
        foreach ($scope in @('Directory', 'Directory\Background')) {
            $verbPath = 'HKCU:\Software\Classes\' + $scope + '\shell\' + $name
            $removedKeys += $verbPath
            Remove-VerbKey -Path $verbPath
        }
    }

    $helperPath = Join-Path $helperDirFull 'open-in-dsh.vbs'
    foreach ($fileName in @('open-in-dsh.vbs', 'helper.json')) {
        $filePath = Join-Path $helperDirFull $fileName
        if (Test-Path -LiteralPath $filePath -PathType Leaf) {
            Remove-Item -LiteralPath $filePath -Force -ErrorAction SilentlyContinue
        }
    }

    # Only drop the helper directory when it is empty: a foreign file means the
    # directory is not exclusively ours.
    if (Test-Path -LiteralPath $helperDirFull -PathType Container) {
        $remaining = @(Get-ChildItem -LiteralPath $helperDirFull -Force -ErrorAction SilentlyContinue)
        if ($remaining.Count -eq 0) {
            Remove-Item -LiteralPath $helperDirFull -Force -ErrorAction SilentlyContinue
        }
    }

    $resultObject = [ordered]@{
        removed = $true
        keys    = @($removedKeys)
    }
    Write-JsonLine (($resultObject | ConvertTo-Json -Compress))
    exit 0
} catch {
    $message = $_.Exception.Message
    if ([string]::IsNullOrEmpty($message)) { $message = 'unknown error' }
    $errorObject = [ordered]@{
        removed = $false
        error   = $message
    }
    Write-JsonLine (($errorObject | ConvertTo-Json -Compress))
    exit 1
}

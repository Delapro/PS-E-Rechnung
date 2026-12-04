#requires -Version 5.1
# SPDX-License-Identifier: Apache-2.0
[CmdletBinding()]
Param(
    [String]$ReportDirectory,
    [Switch]$SkipInstall,
    [String]$VeraCorpusRef = 'master',
    [String]$MustangCorpusRef = 'master',
    [String]$XRechnungTestsRef = 'v2026-01-31'
)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $root 'PS-E-Rechnung.PS1')
if (-not $ReportDirectory) {
    $ReportDirectory = Join-Path $env:TEMP ('erechnung-reports-' + [guid]::NewGuid().ToString('N'))
}
$ReportDirectory = [IO.Path]::GetFullPath($ReportDirectory)
[void](New-Item -ItemType Directory -Path $ReportDirectory -Force)
$fixtures = Join-Path $env:TEMP ('erechnung-fixtures-' + [guid]::NewGuid().ToString('N'))
[void](New-Item -ItemType Directory -Path $fixtures)
$results = New-Object 'System.Collections.Generic.List[object]'

function Assert-IntegrationEqual {
    Param($Actual, $Expected, [string]$Label)
    if ($Expected -is [bool]) {
        if ($Actual -isnot [bool] -or $Actual -ne $Expected) {
            throw "$Label`: expected Boolean '$Expected', got '$Actual'"
        }
    } elseif ($Actual -cne $Expected) {
        throw "$Label`: expected '$Expected', got '$Actual'"
    }
}
function Assert-IntegrationPresent {
    Param($Value, [string]$Label)
    if ([string]::IsNullOrWhiteSpace([string]$Value)) { throw "$Label is empty" }
}
function Invoke-IntegrationCase {
    Param([string]$Name, [scriptblock]$Body)
    Write-Host "=== $Name ==="
    try {
        & $Body | Out-Host
        $results.Add([pscustomobject]@{ Test=$Name; Status='PASS'; Detail='' })
        Write-Host "PASS: $Name" -ForegroundColor Green
    } catch {
        $detail = $_.Exception.Message
        $results.Add([pscustomobject]@{ Test=$Name; Status='FAIL'; Detail=$detail })
        Write-Host "FAIL: $Name - $detail" -ForegroundColor Red
        Write-Host $_.ScriptStackTrace
    }
}
function Get-IntegrationFixture {
    Param([string]$Repository, [string]$Ref, [string]$Path, [string]$Name)
    # Encode each path segment, preserving directory separators.
    $encoded = ($Path.Split('/') | ForEach-Object { [uri]::EscapeDataString($_) }) -join '/'
    $url = "https://raw.githubusercontent.com/$Repository/$Ref/$encoded"
    $dest = Join-Path $fixtures $Name
    Write-Verbose "Download: $url"
    Invoke-WebRequest -UseBasicParsing -Uri $url -OutFile $dest -ErrorAction Stop
    if ((Get-Item -LiteralPath $dest).Length -eq 0) { throw "Empty fixture: $url" }
    if ($Name -like '*.pdf') {
        $stream = [IO.File]::OpenRead($dest)
        try {
            $bytes = New-Object byte[] 5
            if ($stream.Read($bytes,0,5) -ne 5 -or [Text.Encoding]::ASCII.GetString($bytes) -ne '%PDF-') { throw "Not a PDF: $url" }
        } finally { $stream.Dispose() }
    }
    [pscustomobject]@{ File=$Name; Source=$url; SHA256=(Get-FileHash -LiteralPath $dest -Algorithm SHA256).Hash } |
        ConvertTo-Json -Compress | Add-Content -LiteralPath (Join-Path $ReportDirectory 'fixtures.jsonl') -Encoding UTF8
    return $dest
}
function Save-IntegrationSummary {
    $results.ToArray() | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath (Join-Path $ReportDirectory 'results.json') -Encoding UTF8
    $results | Format-Table -AutoSize -Wrap | Out-Host
    if ($env:GITHUB_STEP_SUMMARY) {
        $lines = @('## E-Rechnung integration tests', '', '| Test | Result |', '| --- | --- |')
        foreach ($item in $results) { $lines += "| $($item.Test) | $($item.Status) |" }
        $lines | Add-Content -LiteralPath $env:GITHUB_STEP_SUMMARY -Encoding UTF8
    }
}
try {
    Invoke-IntegrationCase 'Install and start veraPDF, Mustang and KoSIT' {
        $java = Get-DLPEInvoiceJava
        Assert-IntegrationPresent $java 'Java executable'
        Write-Host "Java: $java"
        if (-not $SkipInstall) { Initialize-ERechnung -InstallMissing -Verbose | Out-Host }
        Assert-IntegrationEqual (Test-VeraPDF) $true 'veraPDF installed'
        Assert-IntegrationEqual (Test-MustangProject) $true 'Mustang installed'
        Assert-IntegrationEqual (Test-KoSITValidator) $true 'KoSIT installed'
        $vera = Get-VeraPDF; $mustang = Get-MustangProject; $kosit = Get-KoSITValidator
        $versions = [pscustomobject]@{
            Java = $java; VeraPDF = $vera.FullName; Mustang = $mustang.FullName
            KoSIT = $kosit.Version; KoSITConfiguration = $kosit.ConfigurationVersion
            XRechnungRules = $kosit.XRechnungRulesVersion
        }
        $versions | Format-List | Out-Host
        $versions | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $ReportDirectory 'versions.json') -Encoding UTF8
    }
    if ($results[0].Status -ne 'PASS') { throw 'Installation/startup failed; validation tests cannot run.' }

    $veraDir = 'PDF_A-1b/6.1 File structure/6.1.5 Document information dictionary'
    Invoke-IntegrationCase 'veraPDF: valid PDF/A-1b' {
        $pdf = Get-IntegrationFixture 'veraPDF/veraPDF-corpus' $VeraCorpusRef "$veraDir/veraPDF test suite 6-1-5-t02-pass-a.pdf" 'pdfa-valid.pdf'
        $r = Invoke-VeraPDFCheck -PdfFile $pdf -Flavour 1b -Detailed -ReportPath (Join-Path $ReportDirectory 'pdfa-valid.xml')
        $r | Select-Object IsValid, Profile, Version, ExitCode | Format-List | Out-Host
        Assert-IntegrationEqual $r.IsValid $true 'PDF/A positive'
    }
    Invoke-IntegrationCase 'veraPDF: invalid PDF/A-1b' {
        $pdf = Get-IntegrationFixture 'veraPDF/veraPDF-corpus' $VeraCorpusRef "$veraDir/veraPDF test suite 6-1-5-t01-fail-a.pdf" 'pdfa-invalid.pdf'
        $r = Invoke-VeraPDFCheck -PdfFile $pdf -Flavour 1b -Detailed -ReportPath (Join-Path $ReportDirectory 'pdfa-invalid.xml')
        $r | Select-Object IsValid, Profile, Version, ExitCode | Format-List | Out-Host
        Assert-IntegrationEqual $r.IsValid $false 'PDF/A negative'
    }
    Invoke-IntegrationCase 'Mustang + veraPDF: valid ZUGFeRD PDF and profile' {
        $pdf = Get-IntegrationFixture 'ZUGFeRD/corpus' $MustangCorpusRef 'ZUGFeRDv2/correct/Mustangproject/MustangGnuaccountingBeispielRE-20201121_508.pdf' 'zugferd-valid.pdf'
        $r = Invoke-ERechnungCheck -File $pdf -ReportDirectory $ReportDirectory
        $r | Select-Object IsValid, MustangValid, PdfAValid, HasInvoiceXml, Format, Profile, Syntax, DeclaredVersion, XmpVersion, PdfAProfile | Format-List | Out-Host
        Assert-IntegrationEqual $r.IsValid $true 'ZUGFeRD overall'
        Assert-IntegrationEqual $r.MustangValid $true 'Mustang positive PDF'
        Assert-IntegrationEqual $r.PdfAValid $true 'PDF/A-3'
        Assert-IntegrationEqual $r.HasInvoiceXml $true 'embedded XML'
        Assert-IntegrationEqual $r.Format 'ZUGFeRD/Factur-X' 'ZUGFeRD format'
        Assert-IntegrationEqual $r.Profile 'EN 16931' 'ZUGFeRD profile'
        Assert-IntegrationEqual $r.Syntax 'CII' 'ZUGFeRD syntax'
        Assert-IntegrationPresent $r.DeclaredVersion 'ZUGFeRD declared version'
        Assert-IntegrationPresent $r.XmpVersion 'ZUGFeRD XMP version'
    }
    Invoke-IntegrationCase 'Mustang: extract and validate invoice XML' {
        $pdf = Join-Path $fixtures 'zugferd-valid.pdf'
        $xml = Join-Path $fixtures 'zugferd-valid.xml'
        $extracted = Export-ZUGFeRDXml -PdfFile $pdf -OutFile $xml
        Assert-IntegrationPresent $extracted.FullName 'extracted file'
        $r = Invoke-MustangCheck -File $xml -ReportPath (Join-Path $ReportDirectory 'mustang-xml-valid.xml')
        $r | Select-Object IsValid, Profile, ReportedProfile, Version, ExitCode | Format-List | Out-Host
        Assert-IntegrationEqual $r.IsValid $true 'Mustang positive XML'
    }
    Invoke-IntegrationCase 'Mustang: reject XML without invoice ID' {
        $xml = Join-Path $fixtures 'zugferd-valid.xml'
        $doc = Read-DLPEInvoiceFileXml -Path $xml
        $id = $doc.SelectSingleNode('/*[local-name()="CrossIndustryInvoice"]/*[local-name()="ExchangedDocument"]/*[local-name()="ID"]')
        if ($null -eq $id) { throw 'Fixture does not contain invoice ID' }
        [void]$id.ParentNode.RemoveChild($id)
        $bad = Join-Path $fixtures 'zugferd-invalid.xml'
        $doc.Save($bad)
        $r = Invoke-MustangCheck -File $bad -ReportPath (Join-Path $ReportDirectory 'mustang-xml-invalid.xml')
        $r | Select-Object IsValid, Status, ExitCode | Format-List | Out-Host
        Assert-IntegrationEqual $r.IsValid $false 'Mustang negative XML'
    }
    foreach ($case in @(@{Suffix='ubl'; Syntax='UBL'}, @{Suffix='uncefact'; Syntax='CII'})) {
        Invoke-IntegrationCase "KoSIT: valid XRechnung $($case.Syntax)" {
            $xml = Get-IntegrationFixture 'itplr-kosit/xrechnung-testsuite' $XRechnungTestsRef "src/test/business-cases/standard/01.01a-INVOICE_$($case.Suffix).xml" "xrechnung-$($case.Suffix).xml"
            $r = Invoke-ERechnungCheck -File $xml -ReportDirectory $ReportDirectory
            $r | Select-Object IsValid, Accepted, Format, Profile, Syntax, DeclaredVersion, XRechnungRulesVersion, ConfigurationVersion, Scenario | Format-List | Out-Host
            Assert-IntegrationEqual $r.IsValid $true 'XRechnung positive'
            Assert-IntegrationEqual $r.Format 'XRechnung' 'XRechnung format'
            Assert-IntegrationEqual $r.Profile 'XRECHNUNG' 'XRechnung profile'
            Assert-IntegrationEqual $r.Syntax $case.Syntax 'XRechnung syntax'
            Assert-IntegrationEqual $r.DeclaredVersion '3.0' 'XRechnung declared version'
            Assert-IntegrationPresent $r.XRechnungRulesVersion 'XRechnung rules version'
            Assert-IntegrationPresent $r.ConfigurationVersion 'KoSIT configuration version'
        }
    }
    Invoke-IntegrationCase 'KoSIT: reject UBL without BuyerReference (BT-10)' {
        $doc = Read-DLPEInvoiceFileXml -Path (Join-Path $fixtures 'xrechnung-ubl.xml')
        $ref = $doc.SelectSingleNode('/*[local-name()="Invoice"]/*[local-name()="BuyerReference"]')
        if ($null -eq $ref) { throw 'Fixture does not contain BuyerReference' }
        [void]$ref.ParentNode.RemoveChild($ref)
        $bad = Join-Path $fixtures 'xrechnung-invalid.xml'
        $doc.Save($bad)
        $r = Invoke-XRechnungCheck -File $bad -ReportDirectory $ReportDirectory
        $r | Select-Object IsValid, Accepted, Scenario, ExitCode | Format-List | Out-Host
        Assert-IntegrationEqual $r.IsValid $false 'XRechnung negative'
        Assert-IntegrationEqual $r.Accepted $false 'KoSIT rejected'
        Assert-IntegrationEqual $r.IsXRechnung $true 'XRechnung scenario preserved'
    }
} finally {
    Save-IntegrationSummary
    Remove-Item -LiteralPath $fixtures -Recurse -Force -ErrorAction SilentlyContinue
}
if (@($results | Where-Object Status -eq 'FAIL').Count -gt 0) { throw 'One or more integration tests failed. See reports and log.' }
Write-Host 'All integration tests passed.' -ForegroundColor Green
# Some validators use nonzero native exit codes for invalid documents. Their
# parsed results were asserted above. Do not propagate an expected native code.
$global:LASTEXITCODE = 0

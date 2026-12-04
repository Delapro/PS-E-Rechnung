# SPDX-License-Identifier: Apache-2.0
# Offline-Tests ohne Pester/Java; absichtlich keine vollstaendigen Rechnungen.
$ErrorActionPreference='Stop'
$root=Split-Path $PSScriptRoot -Parent
foreach ($file in (Get-ChildItem -LiteralPath $root -Recurse -Filter '*.PS1')) {
    $tokens=$null; $errors=$null
    $null=[System.Management.Automation.Language.Parser]::ParseFile($file.FullName,[ref]$tokens,[ref]$errors)
    if ($errors.Count) { throw "$($file.Name): $($errors -join '; ')" }
}
. (Join-Path $root 'PS-E-Rechnung.PS1')
function Assert-Equal($Actual,$Expected,[string]$Label) { if ($Actual -ne $Expected) { throw "$Label`: expected '$Expected', got '$Actual'" } }
function Get-TestCII([string]$ID) {
    Read-DLPEInvoiceXml -Text @"
<rsm:CrossIndustryInvoice xmlns:rsm="urn:un:unece:uncefact:data:standard:CrossIndustryInvoice:100" xmlns:ram="urn:un:unece:uncefact:data:standard:ReusableAggregateBusinessInformationEntity:100"><rsm:ExchangedDocumentContext><ram:GuidelineSpecifiedDocumentContextParameter><ram:ID>$ID</ram:ID></ram:GuidelineSpecifiedDocumentContextParameter></rsm:ExchangedDocumentContext></rsm:CrossIndustryInvoice>
"@
}
$xr='urn:cen.eu:en16931:2017#compliant#urn:xeinkauf.de:kosit:xrechnung_3.0'
$cii=Get-DLPEInvoiceInformationFromXml -Xml (Get-TestCII $xr)
Assert-Equal $cii.Format 'XRechnung' 'CII format'
Assert-Equal $cii.DeclaredVersion '3.0' 'XR version'
Assert-Equal $cii.ExactReleaseVersion $null 'no invented patch'
$extension=Get-DLPEInvoiceInformationFromXml -Xml (Get-TestCII "$xr#conformant#urn:xeinkauf.de:kosit:extension:xrechnung_3.0")
Assert-Equal $extension.Profile 'XRECHNUNG EXTENSION' 'extension'
$cvd=Get-DLPEInvoiceInformationFromXml -Xml (Get-TestCII "$xr#compliant#urn:xeinkauf.de:kosit:xrechnung:cvd_0.9")
Assert-Equal $cvd.Profile 'XRECHNUNG CVD' 'CVD'
Assert-Equal $cvd.CvdVersion '0.9' 'CVD version'
$ubl=Read-DLPEInvoiceXml -Text "<Invoice xmlns='urn:oasis:names:specification:ubl:schema:xsd:Invoice-2' xmlns:cbc='urn:oasis:names:specification:ubl:schema:xsd:CommonBasicComponents-2'><cbc:CustomizationID>$xr</cbc:CustomizationID></Invoice>"
Assert-Equal (Get-DLPEInvoiceInformationFromXml -Xml $ubl).Syntax 'UBL' 'UBL syntax'
$basic=Get-DLPEInvoiceInformationFromXml -Xml (Get-TestCII 'urn:cen.eu:en16931:2017#compliant#urn:factur-x.eu:1p0:basic')
Assert-Equal $basic.Profile 'BASIC' 'Factur-X basic'
Assert-Equal $basic.DeclaredVersion '1.0' 'Factur-X family version'
$xmp=Read-DLPEInvoiceXml -Text '<report><jobs><job><featuresReport><metadata><xmpPackage><rdf:Description xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#" xmlns:fx="urn:factur-x:pdfa:CrossIndustryDocument:invoice:1p0#" fx:Version="1.0"><fx:ConformanceLevel>EN 16931</fx:ConformanceLevel></rdf:Description></xmpPackage></metadata></featuresReport></job></jobs></report>'
$en=Get-DLPEInvoiceInformationFromXml -Xml (Get-TestCII 'urn:cen.eu:en16931:2017') -Container PDF -VeraReport $xmp
Assert-Equal $en.Format 'ZUGFeRD/Factur-X' 'PDF family'
Assert-Equal $en.XmpVersion '1.0' 'XMP attribute'
Assert-Equal $en.XmpProfile 'EN 16931' 'XMP element'
$bad=Read-DLPEInvoiceXml -Text "<Invoice xmlns='urn:unrelated'><CustomizationID>$xr</CustomizationID></Invoice>"
Assert-Equal (Get-DLPEInvoiceInformationFromXml -Xml $bad).Format 'Unknown' 'unrelated XML'
$blocked=$false; try { $null=Read-DLPEInvoiceXml -Text '<!DOCTYPE x [<!ENTITY x "test">]><x>&x;</x>' } catch { $blocked=$true }
Assert-Equal $blocked $true 'DTD blocked'
Write-Host 'Offline smoke tests passed.'

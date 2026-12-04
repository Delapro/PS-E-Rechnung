#requires -Version 5.1
# SPDX-License-Identifier: Apache-2.0
<#
.SYNOPSIS
    DelaproERechnung: veraPDF, Mustangproject, KoSIT und E-Rechnungen.
.DESCRIPTION
    Per Dot-Sourcing laden. Java 21 empfohlen; Werkzeuge werden separat installiert.
    Installationen erfolgen im Benutzerprofil, Releases werden nicht automatisch
    waehrend einer Pruefung aktualisiert. Alte Versionen bleiben erhalten.
    Prueffehler der Werkzeuge werfen Exceptions; fachlich ungueltige Dokumente
    liefern IsValid = $false, sofern ein auswertbarer Bericht vorliegt.
#>

Function Get-DLPEInvoiceRoot {
    Param([String]$InstallPath)
    if (-not $InstallPath) { $InstallPath = Join-Path $env:LOCALAPPDATA 'Delapro\ERechnung' }
    $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($InstallPath)
}

Function Get-DLPEInvoiceJava {
    [CmdletBinding()] Param()
    $java = $null
    if (Get-Command Get-OpenJDK -ErrorAction SilentlyContinue) {
        $java = @(Get-OpenJDK | Where-Object { $_ -and $_.FullName -and (Test-Path -LiteralPath $_.FullName -PathType Leaf) } | Select-Object -First 1)
        if ($java.Count -gt 0) { return $java[0].FullName }
    }
    if ($env:JAVA_HOME) {
        $candidate = Join-Path $env:JAVA_HOME 'bin\java.exe'
        if (Test-Path -LiteralPath $candidate -PathType Leaf) { return $candidate }
    }
    $cmd = Get-Command java.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($cmd) { return $cmd.Source }
    foreach ($base in @($env:ProgramFiles, ${env:ProgramFiles(x86)})) {
        if (-not $base) { continue }
        $found = Get-ChildItem -Path (Join-Path $base 'Amazon Corretto\jdk*\bin\java.exe') -File -ErrorAction SilentlyContinue | Sort-Object -Property @{Expression={ if ($_.Directory.Parent.Name -match 'jdk(\d+(?:\.\d+){0,3})') { [version]($Matches[1] + $(if ($Matches[1] -notmatch '\.') { '.0' })) } else { [version]'0.0' } };Descending=$true} | Select-Object -First 1
        if ($found) { return $found.FullName }
    }
    throw 'Java nicht gefunden. Zuerst Install-OpenJDK -Version 21 -Platform x64 ausfuehren.'
}

# Windows-Argumentquotierung fuer ProcessStartInfo (.NET Framework / PS 5.1).
Function ConvertTo-DLPEInvoiceArgument {
    Param([AllowEmptyString()][String]$Value)
    '"' + [regex]::Replace([regex]::Replace($Value, '(\\*)"', '$1$1\"'), '(\\+)$', '$1$1') + '"'
}

Function Invoke-DLPEInvoiceJava {
    [CmdletBinding()]
    Param([Parameter(Mandatory)][String[]]$Arguments, [String]$WorkingDirectory = $env:TEMP,
          [ValidateRange(1,3600)][Int]$TimeoutSeconds = 300)
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = Get-DLPEInvoiceJava
    $psi.Arguments = (@('-Dfile.encoding=UTF-8') + $Arguments | ForEach-Object { ConvertTo-DLPEInvoiceArgument $_ }) -join ' '
    $psi.WorkingDirectory = $WorkingDirectory
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.RedirectStandardInput = $true
    $psi.StandardOutputEncoding = [Text.Encoding]::UTF8
    $psi.StandardErrorEncoding = [Text.Encoding]::UTF8
    $p = New-Object System.Diagnostics.Process
    $p.StartInfo = $psi
    try {
        [void]$p.Start()
        $p.StandardInput.Close()
        $outTask = $p.StandardOutput.ReadToEndAsync()
        $errTask = $p.StandardError.ReadToEndAsync()
        if (-not $p.WaitForExit($TimeoutSeconds * 1000)) {
            $p.Kill()
            $p.WaitForExit()
            throw "Java-Prozess nach $TimeoutSeconds Sekunden abgebrochen."
        }
        [pscustomobject]@{ ExitCode = $p.ExitCode; StdOut = $outTask.GetAwaiter().GetResult(); StdErr = $errTask.GetAwaiter().GetResult() }
    } finally { $p.Dispose() }
}

Function Get-DLPEInvoiceReleaseAsset {
    [CmdletBinding()]
    Param([Parameter(Mandatory)][String]$Repository, [Parameter(Mandatory)][String]$Pattern,
          [String]$Tag)
    $endpoint = if ($Tag) { 'tags/' + [uri]::EscapeDataString($Tag) } else { 'latest' }
    $release = Invoke-RestMethod -Uri "https://api.github.com/repos/$Repository/releases/$endpoint" `
        -Headers @{ 'User-Agent' = 'Delapro-ERechnung'; Accept = 'application/vnd.github+json' } -ErrorAction Stop
    if ($release.draft -or $release.prerelease) { throw "Kein stabiles Release: $Repository" }
    $assets = @($release.assets | Where-Object { $_.name -match $Pattern })
    if ($assets.Count -ne 1) { throw "Kein eindeutiges Release-Asset fuer $Repository ($Pattern)." }
    [pscustomobject]@{ Tag = $release.tag_name; Asset = $assets[0] }
}

Function Save-DLPEInvoiceAsset {
    [CmdletBinding()]
    Param([Parameter(Mandatory)]$Asset, [Parameter(Mandatory)][String]$Destination)
    Write-Verbose "Download: $($Asset.browser_download_url)"
    Invoke-WebRequest -UseBasicParsing -Uri $Asset.browser_download_url -OutFile $Destination -ErrorAction Stop
    if ((Get-Item -LiteralPath $Destination).Length -ne [long]$Asset.size) { throw 'Downloadgroesse stimmt nicht ueberein.' }
    $digestProperty = $Asset.PSObject.Properties['digest']
    if ($digestProperty -and $digestProperty.Value -match '^sha256:([a-fA-F0-9]{64})$') {
        $expected = $Matches[1]
        if ((Get-FileHash -LiteralPath $Destination -Algorithm SHA256).Hash -ne $expected) { throw 'SHA256-Pruefung fehlgeschlagen.' }
    } else { Write-Warning 'GitHub liefert keinen SHA256-Digest. Nur Downloadgroesse geprueft.' }
}

Function New-DLPEInvoiceTemp {
    $path = Join-Path $env:TEMP ('Delapro-ERechnung-' + [guid]::NewGuid().ToString('N'))
    [void](New-Item -Path $path -ItemType Directory -ErrorAction Stop)
    $path
}

Function Read-DLPEInvoiceXml {
    Param([Parameter(Mandatory)][String]$Text)
    $settings = New-Object System.Xml.XmlReaderSettings
    $settings.DtdProcessing = [System.Xml.DtdProcessing]::Prohibit
    $settings.XmlResolver = $null
    $sr = New-Object System.IO.StringReader($Text)
    $reader = [System.Xml.XmlReader]::Create($sr, $settings)
    try {
        $xml = New-Object System.Xml.XmlDocument
        $xml.XmlResolver = $null
        $xml.Load($reader)
        return ,$xml
    } finally { $reader.Dispose(); $sr.Dispose() }
}

Function Get-DLPEInvoiceFile {
    Param([Parameter(Mandatory)][String]$Path, [String[]]$Extension)
    $file = Get-Item -LiteralPath $Path -ErrorAction Stop
    if ($file.PSIsContainer -or ($Extension -and $file.Extension -notin $Extension)) { throw "Unzulaessiger Dateityp: $Path" }
    $file
}

Function Save-DLPEInvoiceReport {
    Param([System.Xml.XmlDocument]$Report, [String]$Path)
    if ($Path) {
        $target = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
        $Report.Save($target)
    }
}

Function Get-MustangProject {
    [CmdletBinding()] Param([String]$InstallPath)
    $root = Join-Path (Get-DLPEInvoiceRoot $InstallPath) 'Mustang'
    if (-not (Test-Path -LiteralPath $root -PathType Container)) { return }
    Get-ChildItem -LiteralPath $root -File -Filter 'Mustang-CLI-*.jar' | Where-Object {
        $_.Name -match '^Mustang-CLI-\d+\.\d+\.\d+(?:\.\d+)?\.jar$'
    } | Sort-Object -Property @{ Expression = { [version]($_.BaseName -replace '^Mustang-CLI-','') }; Descending = $true } | Select-Object -First 1
}

Function Test-MustangProject {
    [CmdletBinding()] Param([String]$InstallPath)
    try {
        $jar = Get-MustangProject -InstallPath $InstallPath
        if (-not $jar) { return $false }
        $run = Invoke-DLPEInvoiceJava -Arguments @('-jar',$jar.FullName,'--help','--disable-file-logging') -TimeoutSeconds 30
        return ($run.ExitCode -eq 0 -and $run.StdOut -match 'Mustangproject')
    } catch { Write-Verbose $_.Exception.Message; return $false }
}

Function Install-MustangProject {
    [CmdletBinding()] Param([String]$InstallPath, [String]$ReleaseTag)
    $rel = Get-DLPEInvoiceReleaseAsset -Repository 'ZUGFeRD/mustangproject' -Pattern '^Mustang-CLI-\d+\.\d+\.\d+(?:\.\d+)?\.jar$' -Tag $ReleaseTag
    $root = Join-Path (Get-DLPEInvoiceRoot $InstallPath) 'Mustang'
    [void](New-Item -Path $root -ItemType Directory -Force -ErrorAction Stop)
    $target = Join-Path $root $rel.Asset.name
    if (Test-Path -LiteralPath $target -PathType Leaf) { Write-Verbose "Bereits installiert: $target"; return (Get-Item -LiteralPath $target) }
    $tmp = Join-Path $root ('.download-' + [guid]::NewGuid().ToString('N') + '.jar')
    try {
        Save-DLPEInvoiceAsset -Asset $rel.Asset -Destination $tmp
        $test = Invoke-DLPEInvoiceJava -Arguments @('-jar',$tmp,'--help','--disable-file-logging') -TimeoutSeconds 60
        if ($test.ExitCode -ne 0 -or $test.StdOut -notmatch 'Mustangproject') { throw "Mustang-Starttest fehlgeschlagen: $($test.StdErr)" }
        Move-Item -LiteralPath $tmp -Destination $target -ErrorAction Stop
        Get-Item -LiteralPath $target
    } finally { if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force } }
}

Function Update-MustangProject {
    [CmdletBinding()] Param([String]$InstallPath)
    Install-MustangProject -InstallPath $InstallPath
}

Function Get-KoSITValidator {
    [CmdletBinding()] Param([String]$InstallPath)
    $root = Join-Path (Get-DLPEInvoiceRoot $InstallPath) 'KoSIT'
    if (-not (Test-Path -LiteralPath $root -PathType Container)) { return }
    $versions = Get-ChildItem -LiteralPath $root -Directory | Where-Object { $_.Name -match '^\d{4}-\d{2}-\d{2}__\d+\.\d+\.\d+(?:\.\d+)?$' } | Sort-Object -Property @{ Expression = { ($_.Name -split '__')[0] }; Descending = $true }, @{ Expression = { [version](($_.Name -split '__')[1]) }; Descending = $true }
    foreach ($dir in $versions) {
        $parts = $dir.Name -split '__'
        $jar = Join-Path $dir.FullName "validator-$($parts[1])-standalone.jar"
        $config = Join-Path $dir.FullName 'configuration'
        if (-not (Test-Path -LiteralPath $jar -PathType Leaf) -or -not (Test-Path -LiteralPath $config -PathType Container)) { continue }
        $scenarios = @(Get-ChildItem -LiteralPath $config -Recurse -File -Filter 'scenarios.xml')
        if ($scenarios.Count -ne 1) { continue }
        $standard = $null
        $manifest = Join-Path $dir.FullName 'release.json'
        if (Test-Path -LiteralPath $manifest) { $standard = (Get-Content -LiteralPath $manifest -Raw | ConvertFrom-Json).XRechnungVersion }
        if (-not $standard) {
            $scenarioDoc = Read-DLPEInvoiceXml -Text ([IO.File]::ReadAllText($scenarios[0].FullName))
            $configName = $scenarioDoc.SelectSingleNode('/*/*[local-name()="name"]')
            if ($configName -and $configName.InnerText -match 'XRechnung\s+(\d+\.\d+\.\d+)') { $standard = $Matches[1] }
        }
        return [pscustomobject]@{ Version = $parts[1]; ConfigurationVersion = $parts[0]; XRechnungRulesVersion = $standard; Jar = $jar; Scenarios = $scenarios[0].FullName; ConfigurationPath = $scenarios[0].DirectoryName; InstallPath = $dir.FullName }
    }
}

Function Test-KoSITValidator {
    [CmdletBinding()] Param([String]$InstallPath)
    try {
        $tool = Get-KoSITValidator -InstallPath $InstallPath
        if (-not $tool) { return $false }
        $run = Invoke-DLPEInvoiceJava -Arguments @('-jar',$tool.Jar,'--help') -TimeoutSeconds 30
        return ($run.ExitCode -eq 0 -and ($run.StdOut + $run.StdErr) -match 'KoSIT|scenarios')
    } catch { Write-Verbose $_.Exception.Message; return $false }
}

Function Install-KoSITValidator {
    [CmdletBinding()] Param([String]$InstallPath, [String]$ValidatorTag, [String]$ConfigurationTag)
    $engine = Get-DLPEInvoiceReleaseAsset -Repository 'itplr-kosit/validator' -Pattern '^validator-\d+\.\d+\.\d+(?:\.\d+)?-standalone\.jar$' -Tag $ValidatorTag
    $rules = Get-DLPEInvoiceReleaseAsset -Repository 'itplr-kosit/validator-configuration-xrechnung' -Pattern '^(?:xrechnung-[\d.]+-validator-configuration-|validator-configuration-xrechnung_[\d.]+_)\d{4}-\d{2}-\d{2}\.zip$' -Tag $ConfigurationTag
    $version = $engine.Asset.name -replace '^validator-','' -replace '-standalone\.jar$',''
    $date = [regex]::Match($rules.Asset.name,'\d{4}-\d{2}-\d{2}').Value
    $root = Join-Path (Get-DLPEInvoiceRoot $InstallPath) 'KoSIT'
    [void](New-Item -Path $root -ItemType Directory -Force -ErrorAction Stop)
    $target = Join-Path $root "${date}__${version}"
    if (Test-Path -LiteralPath $target -PathType Container) { Write-Verbose "Bereits installiert: $target"; return (Get-Item -LiteralPath $target) }
    $tmp = Join-Path $root ('.download-' + [guid]::NewGuid().ToString('N'))
    [void](New-Item -Path $tmp -ItemType Directory -ErrorAction Stop)
    try {
        $jar = Join-Path $tmp $engine.Asset.name
        $zip = Join-Path $tmp $rules.Asset.name
        Save-DLPEInvoiceAsset -Asset $engine.Asset -Destination $jar
        Save-DLPEInvoiceAsset -Asset $rules.Asset -Destination $zip
        $config = Join-Path $tmp 'configuration'
        Expand-Archive -LiteralPath $zip -DestinationPath $config -ErrorAction Stop
        $scenarios = @(Get-ChildItem -LiteralPath $config -Recurse -File -Filter 'scenarios.xml')
        if ($scenarios.Count -ne 1) { throw 'scenarios.xml nicht eindeutig im Konfigurationsarchiv gefunden.' }
        $test = Invoke-DLPEInvoiceJava -Arguments @('-jar',$jar,'--help') -TimeoutSeconds 60
        if ($test.ExitCode -ne 0 -or ($test.StdOut + $test.StdErr) -notmatch 'KoSIT|scenarios') { throw "KoSIT-Starttest fehlgeschlagen: $($test.StdErr)" }
        $standard = [regex]::Match($rules.Asset.name,'\d+\.\d+\.\d+').Value
        @{ XRechnungVersion = $standard; RulesTag = $rules.Tag; EngineTag = $engine.Tag } | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $tmp 'release.json') -Encoding UTF8
        Remove-Item -LiteralPath $zip -Force -ErrorAction Stop
        Move-Item -LiteralPath $tmp -Destination $target -ErrorAction Stop
        Get-Item -LiteralPath $target
    } finally { if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force } }
}

Function Update-KoSITValidator {
    [CmdletBinding()] Param([String]$InstallPath)
    Install-KoSITValidator -InstallPath $InstallPath
}

Function Invoke-MustangCheck {
    [CmdletBinding()]
    Param([Parameter(Mandatory,Position=0)][Alias('pdfFile','XmlFile')][String]$File,
          [String]$InstallPath, [String]$ReportPath)
    $inputFile = Get-DLPEInvoiceFile -Path $File -Extension @('.pdf','.xml')
    $jar = Get-MustangProject -InstallPath $InstallPath
    if (-not $jar) { throw 'Mustang fehlt. Install-MustangProject ausfuehren.' }
    Write-Verbose "Mustang prueft: $($inputFile.FullName)"
    $run = Invoke-DLPEInvoiceJava -Arguments @('-jar',$jar.FullName,'--action','validate','--source',$inputFile.FullName,'--disable-file-logging')
    try { $report = Read-DLPEInvoiceXml -Text $run.StdOut.TrimStart([char]0xFEFF) } catch { throw "Kein auswertbarer Mustang-XML-Bericht (ExitCode $($run.ExitCode)): $($run.StdErr)" }
    $summary = $report.SelectSingleNode('/*[local-name()="validation"]/*[local-name()="summary"]/@status')
    if (-not $summary -or $summary.Value -notin @('valid','invalid')) { throw 'Unbekannter Mustang-Pruefstatus.' }
    if ($summary.Value -eq 'valid' -and $run.ExitCode -ne 0) { throw "Widerspruechlicher Mustang-Exitcode: $($run.ExitCode)" }
    if ($ReportPath) {
        $reportTarget = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($ReportPath)
        if ($reportTarget -eq $inputFile.FullName) { throw 'ReportPath darf die Eingabedatei nicht ueberschreiben.' }
        if ([IO.Path]::GetExtension($reportTarget) -ne '.xml') { throw 'ReportPath muss die Endung .xml besitzen.' }
    }
    Save-DLPEInvoiceReport -Report $report -Path $ReportPath
    $messages = @($report.SelectNodes('//*[local-name()="error" or local-name()="warning" or local-name()="notice"]') | ForEach-Object {
        [pscustomobject]@{ Level = $_.LocalName; Code = $_.GetAttribute('type'); Text = $_.InnerText.Trim() }
    })
    $info = [pscustomobject]@{Format='Unknown';Profile=$null;DeclaredVersion=$null;VersionSource=$null;ExactReleaseVersion=$null;GuidelineID=$null}
    if ($inputFile.Extension -eq '.xml') { $info = Get-ERechnungInformation -File $inputFile.FullName }
    $reportedProfile = $report.SelectSingleNode('/*[local-name()="validation"]/*[local-name()="xml"]/*[local-name()="info"]/*[local-name()="profile"]')
    [pscustomobject]@{ Information = $info; Format = $info.Format; Profile = $info.Profile; DeclaredVersion = $info.DeclaredVersion; VersionSource = $info.VersionSource; ExactReleaseVersion = $info.ExactReleaseVersion; GuidelineID = $info.GuidelineID; ReportedProfile = $(if ($reportedProfile) { $reportedProfile.InnerText }); File = $inputFile.FullName; Validator = 'Mustang'; Version = $jar.BaseName -replace '^Mustang-CLI-',''; IsValid = ($summary.Value -eq 'valid'); Status = $summary.Value; ExitCode = $run.ExitCode; Messages = $messages; Report = $report; ReportPath = $ReportPath; StdErr = $run.StdErr }
}

Function Export-ZUGFeRDXml {
    [CmdletBinding()]
    Param([Parameter(Mandatory,Position=0)][Alias('File')][String]$PdfFile,
          [Parameter(Mandatory,Position=1)][String]$OutFile, [String]$InstallPath, [Switch]$Force)
    $inputFile = Get-DLPEInvoiceFile -Path $PdfFile -Extension '.pdf'
    $target = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutFile)
    if ([IO.Path]::GetExtension($target) -ne '.xml') { throw 'OutFile muss die Endung .xml besitzen.' }
    if ((Test-Path -LiteralPath $target) -and -not $Force) { throw "Zieldatei existiert bereits: $target" }
    $jar = Get-MustangProject -InstallPath $InstallPath
    if (-not $jar) { throw 'Mustang fehlt. Install-MustangProject ausfuehren.' }
    $tmp = New-DLPEInvoiceTemp
    try {
        $xmlFile = Join-Path $tmp 'invoice.xml'
        $run = Invoke-DLPEInvoiceJava -Arguments @('-jar',$jar.FullName,'--action','extract','--source',$inputFile.FullName,'--out',$xmlFile,'--disable-file-logging')
        if ($run.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $xmlFile -PathType Leaf)) { throw "Keine Rechnungs-XML extrahiert: $($run.StdErr) $($run.StdOut)" }
        if ((Get-Item -LiteralPath $xmlFile).Length -eq 0) { throw 'Extrahierte XML-Datei ist leer.' }
        Copy-Item -LiteralPath $xmlFile -Destination $target -Force:$Force -ErrorAction Stop
        Get-Item -LiteralPath $target
    } finally { Remove-Item -LiteralPath $tmp -Recurse -Force }
}

Function Invoke-XRechnungCheck {
    [CmdletBinding()]
    Param([Parameter(Mandatory,Position=0)][Alias('XmlFile')][String]$File,
          [String]$InstallPath, [String]$ReportDirectory)
    $inputFile = Get-DLPEInvoiceFile -Path $File -Extension '.xml'
    $info = Get-ERechnungInformation -File $inputFile.FullName
    $tool = Get-KoSITValidator -InstallPath $InstallPath
    if (-not $tool) { throw 'KoSIT fehlt. Install-KoSITValidator ausfuehren.' }
    $tmp = New-DLPEInvoiceTemp
    try {
        $run = Invoke-DLPEInvoiceJava -Arguments @('-jar',$tool.Jar,'-s',$tool.Scenarios,'-r',$tool.ConfigurationPath,'-o',$tmp,'-h',$inputFile.FullName) -WorkingDirectory $tmp
        $reports = @(Get-ChildItem -LiteralPath $tmp -File -Filter '*-report.xml')
        if ($reports.Count -ne 1) { throw "Kein eindeutiger KoSIT-Bericht (ExitCode $($run.ExitCode)): $($run.StdErr) $($run.StdOut)" }
        $report = Read-DLPEInvoiceFileXml -Path $reports[0].FullName
        $ns = New-Object System.Xml.XmlNamespaceManager($report.NameTable)
        $ns.AddNamespace('rep','http://www.xoev.de/de/validator/varl/1')
        $assessment = $report.SelectSingleNode('/rep:report/rep:assessment', $ns)
        if (-not $assessment) { throw 'KoSIT-Bericht ohne Bewertung.' }
        $accept = $assessment.SelectSingleNode('rep:accept', $ns)
        $reject = $assessment.SelectSingleNode('rep:reject', $ns)
        if (($null -ne $accept) -eq ($null -ne $reject)) { throw 'KoSIT-Bewertung nicht eindeutig.' }
        $scenario = $report.SelectSingleNode('/rep:report/rep:scenarioMatched/*[local-name()="scenario"]/*[local-name()="name"]', $ns)
        $scenarioName = if ($scenario) { $scenario.InnerText } else { '' }
        # Eine generische EN16931-Annahme darf nicht als XRechnung gelten.
        $isXRechnung = $info.Format -eq 'XRechnung' -and $scenarioName -match '^EN16931 XRechnung\b' -and $scenarioName -notmatch 'fallback'
        $accepted = $null -ne $accept
        $messages = @($report.SelectNodes('//rep:message', $ns) | ForEach-Object {
            [pscustomobject]@{ Level = $_.GetAttribute('level'); Code = $_.GetAttribute('code'); Text = $_.InnerText.Trim() }
        })
        $xmlPath = $null; $htmlPath = $null
        if ($ReportDirectory) {
            $base = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($ReportDirectory)
            $dest = Join-Path $base ($inputFile.BaseName + '-' + [guid]::NewGuid().ToString('N'))
            [void](New-Item -Path $dest -ItemType Directory -Force -ErrorAction Stop)
            $xmlPath = Join-Path $dest $reports[0].Name
            Copy-Item -LiteralPath $reports[0].FullName -Destination $xmlPath -ErrorAction Stop
            $html = Get-ChildItem -LiteralPath $tmp -File -Filter '*-report.html' | Select-Object -First 1
            if ($html) { $htmlPath = Join-Path $dest $html.Name; Copy-Item -LiteralPath $html.FullName -Destination $htmlPath -ErrorAction Stop }
        }
        [pscustomobject]@{ Information = $info; Format = $info.Format; Profile = $info.Profile; Syntax = $info.Syntax; DeclaredVersion = $info.DeclaredVersion; VersionSource = $info.VersionSource; ExactReleaseVersion = $info.ExactReleaseVersion; GuidelineID = $info.GuidelineID; XRechnungRulesVersion = $tool.XRechnungRulesVersion; File = $inputFile.FullName; Validator = 'KoSIT'; Version = $tool.Version; ConfigurationVersion = $tool.ConfigurationVersion; IsValid = ($accepted -and $isXRechnung); Accepted = $accepted; IsXRechnung = $isXRechnung; Scenario = $scenarioName; ExitCode = $run.ExitCode; Messages = $messages; Report = $report; ReportPath = $xmlPath; HtmlReportPath = $htmlPath; StdErr = $run.StdErr }
    } finally { Remove-Item -LiteralPath $tmp -Recurse -Force }
}

Function Invoke-ZUGFeRDCheck {
    [CmdletBinding()]
    Param([Parameter(Mandatory,Position=0)][Alias('File')][String]$PdfFile,
          [String]$InstallPath, [String]$VeraPDFPath,
          [String]$ReportDirectory)
    $inputFile = Get-DLPEInvoiceFile -Path $PdfFile -Extension '.pdf'
    $mustang = Invoke-MustangCheck -File $inputFile.FullName -InstallPath $InstallPath
    $tmp = New-DLPEInvoiceTemp
    try {
        $veraResult = Invoke-VeraPDFCheck -PdfFile $inputFile.FullName -VeraPDFPath $VeraPDFPath -Flavour 0 -ExtractMetadata -Detailed
        $veraReport = $veraResult.Report
        $veraExit = $veraResult.ExitCode
        $validations = @($veraReport.SelectNodes('/*[local-name()="report"]/*[local-name()="jobs"]/*[local-name()="job"]/*[local-name()="validationReport"]'))
        if ($validations.Count -eq 0 -or @($validations | Where-Object { $_.GetAttribute('isCompliant') -notin @('true','false') }).Count -gt 0) { throw 'veraPDF-Bericht ohne Konformitaetsergebnis.' }
        $pdfA3Reports = @($validations | Where-Object { $_.GetAttribute('profileName') -match 'PDF/A-3[ABU]\b' })
        $profile = ($validations | ForEach-Object { $_.GetAttribute('profileName') }) -join '; '
        $pdfValid = $pdfA3Reports.Count -gt 0 -and @($pdfA3Reports | Where-Object { $_.GetAttribute('isCompliant') -ne 'true' }).Count -eq 0
        $invoiceXml = $null; $xmlError = $null; $isInvoice = $false
        try {
            $extracted = Export-ZUGFeRDXml -PdfFile $inputFile.FullName -OutFile (Join-Path $tmp 'invoice.xml') -InstallPath $InstallPath
            # XML-Datei anhand BOM / XML-Deklaration lesen, DTDs verbieten.
            $settings = New-Object System.Xml.XmlReaderSettings
            $settings.DtdProcessing = [System.Xml.DtdProcessing]::Prohibit
            $settings.XmlResolver = $null
            $reader = [System.Xml.XmlReader]::Create($extracted.FullName,$settings)
            try {
                $invoiceXml = New-Object System.Xml.XmlDocument
                $invoiceXml.XmlResolver = $null
                $invoiceXml.Load($reader)
            } finally { $reader.Dispose() }
            $isInvoice = ($invoiceXml.DocumentElement.LocalName -in @('CrossIndustryInvoice','CrossIndustryDocument'))
        } catch { $xmlError = $_.Exception.Message }
        $info = [pscustomobject]@{Format='Unknown'; Profile=$null; Syntax=$null; DeclaredVersion=$null; VersionSource=$null; ExactReleaseVersion=$null; GuidelineID=$null; XmpVersion=$null; XmpProfile=$null; VersionFamily=$null}; $xrechnung = $null
        if ($isInvoice) { $info = Get-DLPEInvoiceInformationFromXml -Xml $invoiceXml -Container PDF -VeraReport $veraReport }
        # Embedded XRechnung must pass the official rules as well.
        if ($info -and $info.Format -eq 'XRechnung') {
            $xrechnung = Invoke-XRechnungCheck -File $extracted.FullName -InstallPath $InstallPath -ReportDirectory $ReportDirectory
            $xrechnung.File = $inputFile.FullName
        }
        $mustangPath = $null; $veraPath = $null
        if ($ReportDirectory) {
            $base = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($ReportDirectory)
            $dest = Join-Path $base ($inputFile.BaseName + '-' + [guid]::NewGuid().ToString('N'))
            [void](New-Item -Path $dest -ItemType Directory -Force -ErrorAction Stop)
            $mustangPath = Join-Path $dest 'mustang-report.xml'; $veraPath = Join-Path $dest 'verapdf-report.xml'
            $mustang.Report.Save($mustangPath); $veraReport.Save($veraPath)
        }
        if ($xmlError -and $mustang.IsValid) { throw "Mustang meldet gueltig, Rechnungs-XML konnte jedoch nicht geprueft werden: $xmlError" }
        [pscustomobject]@{ Information = $info; Format = $info.Format; Profile = $info.Profile; Syntax = $info.Syntax; DeclaredVersion = $info.DeclaredVersion; VersionSource = $info.VersionSource; ExactReleaseVersion = $info.ExactReleaseVersion; GuidelineID = $info.GuidelineID; XmpVersion = $info.XmpVersion; VersionFamily = $info.VersionFamily; Container = 'PDF'; XmpProfile = $info.XmpProfile; XRechnung = $xrechnung; XRechnungValid = $(if ($xrechnung) { $xrechnung.IsValid }); File = $inputFile.FullName; IsValid = ($mustang.IsValid -and $pdfValid -and $isInvoice -and $info.Format -ne 'Unknown' -and ($null -eq $xrechnung -or $xrechnung.IsValid)); MustangValid = $mustang.IsValid; PdfAValid = $pdfValid; PdfAProfile = $profile; HasInvoiceXml = $isInvoice; ExtractionError = $xmlError; Mustang = $mustang; VeraPDFReport = $veraReport; VeraPDFExitCode = $veraExit; InvoiceXml = $invoiceXml; MustangReportPath = $mustangPath; VeraPDFReportPath = $veraPath }
    } finally { Remove-Item -LiteralPath $tmp -Recurse -Force }
}

Function Invoke-ERechnungCheck {
    [CmdletBinding()]
    Param([Parameter(Mandatory,Position=0)][String]$File,
          [ValidateSet('Auto','XRechnung','ZUGFeRD','Mustang')][String]$Format = 'Auto',
          [String]$InstallPath, [String]$ReportDirectory, [String]$VeraPDFPath)
    $inputFile = Get-DLPEInvoiceFile -Path $File -Extension @('.pdf','.xml')
    if ($Format -eq 'Auto') { $Format = if ($inputFile.Extension -eq '.pdf') { 'ZUGFeRD' } elseif ((Get-ERechnungInformation -File $inputFile.FullName).Format -eq 'XRechnung') { 'XRechnung' } else { 'Mustang' } }
    switch ($Format) {
        'ZUGFeRD' { Invoke-ZUGFeRDCheck -PdfFile $inputFile.FullName -InstallPath $InstallPath -ReportDirectory $ReportDirectory -VeraPDFPath $VeraPDFPath }
        'XRechnung' { Invoke-XRechnungCheck -File $inputFile.FullName -InstallPath $InstallPath -ReportDirectory $ReportDirectory }
        'Mustang' {
            $reportPath = $null
            if ($ReportDirectory) {
                $base = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($ReportDirectory)
                $dest = Join-Path $base ($inputFile.BaseName + '-' + [guid]::NewGuid().ToString('N'))
                [void](New-Item -Path $dest -ItemType Directory -Force -ErrorAction Stop)
                $reportPath = Join-Path $dest 'mustang-report.xml'
            }
            Invoke-MustangCheck -File $inputFile.FullName -InstallPath $InstallPath -ReportPath $reportPath
        }
    }
}

# --- veraPDF (keine Binaries im Repository) ---
Function Get-VeraPDF {
    [CmdletBinding()] Param([Alias('InstallPath')][String]$VeraPDFPath)
    if ($VeraPDFPath) { $dirs = @($VeraPDFPath) } else {
        $root = Join-Path (Get-DLPEInvoiceRoot) 'veraPDF'
        $dirs = @()
        if (Test-Path -LiteralPath $root) {
            $dirs = @(Get-ChildItem -LiteralPath $root -Directory | Where-Object Name -Match '^\d+\.\d+\.\d+$' | Sort-Object @{Expression={[version]$_.Name};Descending=$true} | ForEach-Object FullName)
        }
        $dirs += Join-Path $env:USERPROFILE 'veraPDF'
    }
    foreach ($dir in $dirs) {
        foreach ($relative in @('verapdf.bat','bin\verapdf.bat')) {
            $bat = Join-Path $dir $relative
            if (Test-Path -LiteralPath $bat -PathType Leaf) { return (Get-Item -LiteralPath $bat) }
        }
    }
}

Function Invoke-DLPVeraPDF {
    [CmdletBinding()] Param([Parameter(Mandatory)][String]$Executable,[Parameter(Mandatory)][String[]]$Arguments)
    # Batch files pass through cmd.exe. Reject characters that can change command interpretation.
    foreach ($arg in (@($Executable) + $Arguments)) {
        if ($arg -match '[%!?"&|<>^\r\n]') { throw 'Dateipfad/Argument enthaelt fuer cmd.exe unsichere Zeichen. Bitte einen anderen Pfad verwenden.' }
    }
    $oldPath = $env:Path; $oldHome = $env:JAVA_HOME
    $tmp = New-DLPEInvoiceTemp
    try {
        $javaBin = Split-Path -Path (Get-DLPEInvoiceJava) -Parent
        $env:JAVA_HOME = Split-Path $javaBin -Parent
        $env:Path = "$javaBin;$oldPath"
        $ErrorActionPreference = 'Continue'; $PSNativeCommandUseErrorActionPreference = $false
        $stderr = Join-Path $tmp 'stderr.txt'
        $stdout = & $Executable @Arguments 2> $stderr | Out-String
        $code = $LASTEXITCODE
        [pscustomobject]@{ StdOut = $stdout; ExitCode = $code; StdErr = (Get-Content -LiteralPath $stderr -Raw -ErrorAction SilentlyContinue) }
    } finally { $env:Path = $oldPath; $env:JAVA_HOME = $oldHome; Remove-Item -LiteralPath $tmp -Recurse -Force }
}

Function Test-VeraPDF {
    [CmdletBinding()] Param([Alias('InstallPath')][String]$VeraPDFPath)
    try {
        $bat = Get-VeraPDF -VeraPDFPath $VeraPDFPath
        if (-not $bat) { return $false }
        $run = Invoke-DLPVeraPDF -Executable $bat.FullName -Arguments @('--version')
        return ($run.ExitCode -eq 0 -and $run.StdOut -match '\d+\.\d+\.\d+')
    } catch { Write-Verbose $_.Exception.Message; return $false }
}

Function Install-VeraPDF {
    [CmdletBinding()] Param([Alias('InstallPath')][String]$VeraPDFPath)
    $tmp = New-DLPEInvoiceTemp
    try {
        $zip = Join-Path $tmp 'verapdf.zip'
        Invoke-WebRequest -UseBasicParsing -Uri 'https://software.verapdf.org/rel/verapdf-installer.zip' -OutFile $zip -ErrorAction Stop
        Write-Verbose 'veraPDF: HTTPS-Download, keine automatische GPG-Signaturpruefung.'
        $unpack = Join-Path $tmp 'unpack'
        Expand-Archive -LiteralPath $zip -DestinationPath $unpack -ErrorAction Stop
        $jars = @(Get-ChildItem -LiteralPath $unpack -Recurse -File -Filter 'verapdf-izpack-installer-*.jar')
        if ($jars.Count -ne 1 -or $jars[0].Name -notmatch '^verapdf-izpack-installer-(\d+\.\d+\.\d+)\.jar$') { throw 'Kein eindeutiger veraPDF-Release-Installer.' }
        $version = $Matches[1]
        if (-not $VeraPDFPath) { $VeraPDFPath = Join-Path (Join-Path (Get-DLPEInvoiceRoot) 'veraPDF') $version }
        $target = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($VeraPDFPath)
        if (Test-Path -LiteralPath $target) {
            $existing = Get-VeraPDF -VeraPDFPath $target
            if ($existing) {
                $check = Invoke-DLPVeraPDF -Executable $existing.FullName -Arguments @('--version')
                if ($check.ExitCode -eq 0 -and $check.StdOut -match ('(?<![\d.])' + [regex]::Escape($version) + '(?![\d.])')) { return $existing }
            }
            throw "Ziel existiert bereits: $target. Bitte separates Versionsverzeichnis verwenden."
        }
        [void](New-Item -ItemType Directory -Path (Split-Path $target -Parent) -Force -ErrorAction Stop)
        $escaped = [Security.SecurityElement]::Escape($target)
        $auto = Join-Path $tmp 'auto-install.xml'
        @"
<AutomatedInstallation langpack="eng">
  <com.izforge.izpack.panels.htmlhello.HTMLHelloPanel id="welcome"/>
  <com.izforge.izpack.panels.target.TargetPanel id="install_dir"><installpath>$escaped</installpath></com.izforge.izpack.panels.target.TargetPanel>
  <com.izforge.izpack.panels.packs.PacksPanel id="sdk_pack_select">
    <pack index="0" name="veraPDF GUI" selected="true"/>
    <pack index="1" name="veraPDF CLI" selected="true"/>
    <pack index="2" name="veraPDF Documentation" selected="false"/>
    <pack index="3" name="veraPDF Sample Plugins" selected="false"/>
  </com.izforge.izpack.panels.packs.PacksPanel>
  <com.izforge.izpack.panels.install.InstallPanel id="install"/>
  <com.izforge.izpack.panels.finish.FinishPanel id="finish"/>
</AutomatedInstallation>
"@ | Set-Content -LiteralPath $auto -Encoding UTF8
        $run = Invoke-DLPEInvoiceJava -Arguments @('-jar',$jars[0].FullName,$auto) -WorkingDirectory $tmp -TimeoutSeconds 600
        if ($run.ExitCode -ne 0 -or -not (Test-VeraPDF -VeraPDFPath $target)) { throw "veraPDF-Installation fehlgeschlagen: $($run.StdErr) $($run.StdOut). Unvollstaendiges Ziel bitte kontrollieren." }
        Get-VeraPDF -VeraPDFPath $target
    } finally { Remove-Item -LiteralPath $tmp -Recurse -Force }
}

Function Update-VeraPDF {
    [CmdletBinding()] Param()
    Install-VeraPDF
}

Function Invoke-VeraPDFCheck {
    [CmdletBinding()] Param([Parameter(Mandatory,Position=0)][Alias('File')][String]$PdfFile,
        [String]$VeraPDFPath,[ValidateSet('0','1a','1b','2a','2b','2u','3a','3b','3u','4','4e','4f','ua1','ua2')][String]$Flavour='0',
        [Switch]$ExtractMetadata,[Switch]$Detailed,[String]$ReportPath)
    $inputFile = Get-DLPEInvoiceFile -Path $PdfFile -Extension '.pdf'
    $bat = Get-VeraPDF -VeraPDFPath $VeraPDFPath
    if (-not $bat) { throw 'veraPDF fehlt. Install-VeraPDF ausfuehren.' }
    $arguments = @('--format','xml','--flavour',$Flavour)
    if ($ExtractMetadata) { $arguments += @('--extract','metadata') }
    $arguments += $inputFile.FullName
    $run = Invoke-DLPVeraPDF -Executable $bat.FullName -Arguments $arguments
    try { $report = Read-DLPEInvoiceXml -Text $run.StdOut.TrimStart([char]0xFEFF) } catch { throw "Kein veraPDF-XML-Bericht (ExitCode $($run.ExitCode)): $($run.StdErr)" }
    $validations = @($report.SelectNodes('/*[local-name()="report"]/*[local-name()="jobs"]/*[local-name()="job"]/*[local-name()="validationReport"]'))
    if ($validations.Count -eq 0 -or @($validations | Where-Object { $_.GetAttribute('isCompliant') -notin @('true','false') }).Count -gt 0) { throw 'veraPDF-Bericht ohne eindeutiges Ergebnis.' }
    if ($ReportPath) {
        if ([IO.Path]::GetExtension($ReportPath) -ne '.xml') { throw 'ReportPath muss .xml sein.' }
        Save-DLPEInvoiceReport -Report $report -Path $ReportPath
    }
    if (-not $Detailed) { return ,$report }
    $release = $report.SelectSingleNode('/*[local-name()="report"]/*[local-name()="buildInformation"]/*[local-name()="releaseDetails"][@id="core"]/@version')
    [pscustomobject]@{File=$inputFile.FullName; Validator='veraPDF'; Version=$(if($release){$release.Value}); IsValid=(@($validations | Where-Object {$_.GetAttribute('isCompliant') -ne 'true'}).Count -eq 0); Profile=($validations | ForEach-Object {$_.GetAttribute('profileName')}) -join '; '; ExitCode=$run.ExitCode; Report=$report; ReportPath=$ReportPath; StdErr=$run.StdErr}
}

# --- Dokumentidentifikation: deklarierte Daten sind keine Validierung ---
Function Get-DLPEInvoiceInformationFromXml {
    Param([Parameter(Mandatory)][System.Xml.XmlDocument]$Xml,[ValidateSet('XML','PDF')][String]$Container='XML',[System.Xml.XmlDocument]$VeraReport)
    $root = $Xml.DocumentElement
    $syntax = 'Unknown'; $format = 'Unknown'; $profile = $null; $version = $null; $source = $null; $id = $null; $process = $null
    $ns = New-Object System.Xml.XmlNamespaceManager($Xml.NameTable)
    if ($root.LocalName -in @('Invoice','CreditNote') -and $root.NamespaceURI -eq "urn:oasis:names:specification:ubl:schema:xsd:$($root.LocalName)-2") {
        $syntax='UBL'; $ns.AddNamespace('cbc','urn:oasis:names:specification:ubl:schema:xsd:CommonBasicComponents-2')
        $node=$root.SelectSingleNode('cbc:CustomizationID',$ns); $processNode=$root.SelectSingleNode('cbc:ProfileID',$ns)
    } elseif ($root.LocalName -eq 'CrossIndustryInvoice' -and $root.NamespaceURI -eq 'urn:un:unece:uncefact:data:standard:CrossIndustryInvoice:100') {
        $syntax='CII'; $ns.AddNamespace('rsm',$root.NamespaceURI); $ns.AddNamespace('ram','urn:un:unece:uncefact:data:standard:ReusableAggregateBusinessInformationEntity:100')
        $node=$root.SelectSingleNode('rsm:ExchangedDocumentContext/ram:GuidelineSpecifiedDocumentContextParameter/ram:ID',$ns)
        $processNode=$root.SelectSingleNode('rsm:ExchangedDocumentContext/ram:BusinessProcessSpecifiedDocumentContextParameter/ram:ID',$ns)
    } elseif ($root.LocalName -eq 'CrossIndustryDocument' -and $root.NamespaceURI -match '^urn:(ferd|un:unece):') {
        $syntax='CII'; $node=$root.SelectSingleNode('./*[local-name()="SpecifiedExchangedDocumentContext"]/*[local-name()="GuidelineSpecifiedDocumentContextParameter"]/*[local-name()="ID"]'); $processNode=$null
    } else { $node=$null; $processNode=$null }
    if ($node) { $id=$node.InnerText.Trim() }; if ($processNode) { $process=$processNode.InnerText.Trim() }
    if ($id -match '(?:^|#)urn:(?:xeinkauf\.de:kosit:|xoev-de:kosit:standard:)xrechnung_(\d+(?:\.\d+){1,2})(?:$|[#_:])') {
        $version=$Matches[1]; $format='XRechnung'; $profile='XRECHNUNG'; $source='GuidelineID'
        if ($id -match 'extension') { $profile='XRECHNUNG EXTENSION' }
        elseif ($id -match 'cvd') { $profile='XRECHNUNG CVD' }
    } elseif ($id -match '(?:^|#)urn:(factur-x\.eu:1p0|zugferd\.de:2p0):(minimum|basicwl|basic|extended)$' -and $syntax -eq 'CII') {
        $family=$Matches[1]; $profile=$Matches[2].ToUpperInvariant(); if ($profile -eq 'BASICWL') {$profile='BASIC WL'}
        $format='ZUGFeRD/Factur-X'; $version=if($family -eq 'zugferd.de:2p0'){'2.0'}else{'1.0'}; $source='GuidelineID (family)'
    } elseif ($id -eq 'urn:cen.eu:en16931:2017') { $format='EN16931'; $profile='EN 16931' }
    elseif ($id -match '^urn:ferd:CrossIndustryDocument:invoice:1p0:(basic|comfort|extended)$' -and $syntax -eq 'CII') { $format='ZUGFeRD'; $profile=$Matches[1].ToUpperInvariant(); $version='1.0'; $source='GuidelineID' }
        $xmpVersion = $null
        $xmpProfile = $null
        $xmpNamespace = $null
        
        if ($null -ne $VeraReport) {
        
            $namespaces = @(
                'urn:factur-x:pdfa:CrossIndustryDocument:invoice:1p0#'
                'urn:zugferd:pdfa:CrossIndustryDocument:invoice:2p0#'
                'urn:ferd:pdfa:CrossIndustryDocument:invoice:1p0#'
            )
        
            $navigator = $VeraReport.CreateNavigator()
            $path = "//*[local-name()='xmpPackage']"
        
            foreach ($uri in $namespaces) {
        
                $versionXPath = @"
        string(
            $path/descendant::*[local-name()='Version' and namespace-uri()='$uri']
            |
            $path/descendant-or-self::*/@*[local-name()='Version' and namespace-uri()='$uri']
        )
        "@
        
                $profileXPath = @"
        string(
            $path/descendant::*[local-name()='ConformanceLevel' and namespace-uri()='$uri']
            |
            $path/descendant-or-self::*/@*[local-name()='ConformanceLevel' and namespace-uri()='$uri']
        )
        "@
        
                $v = ([string]$navigator.Evaluate($versionXPath)).Trim()
                $c = ([string]$navigator.Evaluate($profileXPath)).Trim()
        
                if ($v -or $c) {
        
                    $xmpNamespace = $uri
        
                    if ($v) {
                        $xmpVersion = $v
                    }
        
                    if ($c) {
                        $xmpProfile = $c
                    }
        
                    break
                }
            }
        
            if ($format -eq 'EN16931' -and
                $syntax -eq 'CII' -and $xmpNamespace) {
        
                $format = 'ZUGFeRD/Factur-X'
            }
        
            if (-not $version -and $xmpVersion -and
                $format -eq 'ZUGFeRD/Factur-X') {
        
                $version = $xmpVersion
                $source = 'XMP (declared)'
            }
        }
    [pscustomobject]@{Container=$Container; Format=$format; Syntax=$syntax; Profile=$profile; DeclaredVersion=$version; VersionSource=$source; ExactReleaseVersion=$null; VersionFamily=$(if($id -match 'factur-x\.eu:1p0' -or $xmpNamespace -match 'factur-x:'){'Factur-X 1.x / ZUGFeRD 2.x'} elseif($id -match 'zugferd\.de:2p0'){'ZUGFeRD 2.0'}); CvdVersion=$(if($id -match 'cvd_(\d+(?:\.\d+)+)'){$Matches[1]}); GuidelineID=$id; BusinessProcessID=$process; XmpVersion=$xmpVersion; XmpProfile=$xmpProfile; XmpNamespace=$xmpNamespace; DocumentType=$root.LocalName}
}

Function Get-ERechnungInformation {
    [CmdletBinding()] Param([Parameter(Mandatory,Position=0)][String]$File,[String]$InstallPath,[String]$VeraPDFPath)
    $inputFile=Get-DLPEInvoiceFile -Path $File -Extension @('.xml','.pdf')
    if ($inputFile.Extension -eq '.xml') { return (Get-DLPEInvoiceInformationFromXml -Xml (Read-DLPEInvoiceFileXml $inputFile.FullName)) }
    $tmp=New-DLPEInvoiceTemp
    try {
        $extracted=Export-ZUGFeRDXml -PdfFile $inputFile.FullName -OutFile (Join-Path $tmp 'invoice.xml') -InstallPath $InstallPath
        $vera=Invoke-VeraPDFCheck -PdfFile $inputFile.FullName -VeraPDFPath $VeraPDFPath -ExtractMetadata -Detailed
        Get-DLPEInvoiceInformationFromXml -Xml (Read-DLPEInvoiceFileXml $extracted.FullName) -Container PDF -VeraReport $vera.Report
    } finally { Remove-Item -LiteralPath $tmp -Recurse -Force }
}

Function Read-DLPEInvoiceFileXml {
    Param([Parameter(Mandatory)][String]$Path)
    $settings=New-Object System.Xml.XmlReaderSettings
    $settings.DtdProcessing=[System.Xml.DtdProcessing]::Prohibit; $settings.XmlResolver=$null
    $reader=[System.Xml.XmlReader]::Create($Path,$settings)
    try { $doc=New-Object System.Xml.XmlDocument; $doc.XmlResolver=$null; $doc.Load($reader); return ,$doc } finally { $reader.Dispose() }
}

Function Initialize-ERechnung {
    [CmdletBinding()] Param([Switch]$InstallMissing,[Switch]$Update)
    if ($InstallMissing -or $Update) {
        if (-not (Get-Command Get-OpenJDK -ErrorAction SilentlyContinue)) { Write-Verbose 'Eigenstaendiger Betrieb mit vorhandener Java-Installation.' }
        try { $null=Get-DLPEInvoiceJava } catch {
            if (Get-Command Install-OpenJDK -ErrorAction SilentlyContinue) { Install-OpenJDK -Version 21 -Platform x64 | Out-Null } else { throw }
        }
        if ($Update -or -not (Test-VeraPDF)) { Install-VeraPDF | Out-Null }
        if ($Update -or -not (Test-MustangProject)) { Install-MustangProject | Out-Null }
        if ($Update -or -not (Test-KoSITValidator)) { Install-KoSITValidator | Out-Null }
    }
    $java=$null; try { $java=Get-DLPEInvoiceJava } catch { Write-Verbose $_.Exception.Message }
    [pscustomobject]@{Java=$java; VeraPDF=(Test-VeraPDF); Mustang=(Test-MustangProject); KoSIT=(Test-KoSITValidator)}
}

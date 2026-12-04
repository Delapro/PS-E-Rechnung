# DelaproERechnung

PowerShell-Funktionen zur lokalen Prüfung von PDF/A, PDF/UA, ZUGFeRD, Factur-X und XRechnung. Eigenständiges Schwesterprojekt von [DelaproInstall](https://github.com/Delapro/DelaproInstall). Windows PowerShell 5.1 und PowerShell 7 unter Windows sind die Zielplattformen; Java 21 LTS wird empfohlen.

## Schnellstart mit DelaproInstall

1. Repository `Delapro/DelaproERechnung` erstellen und diese Dateien in den Branch `master` übernehmen (oder den tatsächlichen Branch beim Laden angeben).
2. Die Funktion aus [`integration/DelaproInstall-Bootstrap.PS1`](integration/DelaproInstall-Bootstrap.PS1) in `DLPInstall.PS1` **vor `CMDLET-ENDE`** einfügen. Vorhandene Funktionen `Get-OpenJDK`, `Test-OpenJDK`, `Install-OpenJDK`, `Initialize-OpenJDK` dort belassen. Die alten veraPDF-Definitionen `Test-VeraPDF`, `Install-VeraPDF`, `Invoke-VeraPDFCheck` nach erfolgreichem Migrationstest entfernen. Die neue Datei ersetzt die bisherige `DLPInstall-ERechnung.PS1`; nicht zusätzlich laden.
3. DelaproInstall wie gewohnt laden. Danach:

```powershell
# Dot-Sourcing: Funktionen in der aufrufenden Sitzung verfügbar machen
. Invoke-DelaproERechnungDownloadAndInit -Verbose

# Bei der Erstinstallation fehlende Werkzeuge installieren
. Invoke-DelaproERechnungDownloadAndInit -InstallMissing -Verbose

# Alternativ getrennt nach dem Laden
Initialize-ERechnung -InstallMissing -Verbose
```

Ohne Schalter lädt der Bootstrap lediglich das PowerShell-Skript und prüft die vorhandenen Werkzeuge. `-InstallMissing` installiert fehlende Werkzeuge; bei fehlendem Java wird, wenn verfügbar, `Install-OpenJDK` aus DelaproInstall aufgerufen (dazu können Adminrechte erforderlich sein). `-Update` lädt aktuelle stabile Drittsoftware-Releases. Bei der Validierung selbst werden keine Updates ausgeführt.

Für einen kontrollierten Produktionsbetrieb zuerst einen geprüften Commit oder ein Release festlegen und dessen tatsächlichen SHA256-Hash aus einem vertrauenswürdigen Kanal beziehen:

```powershell
. Invoke-DelaproERechnungDownloadAndInit -Ref $GepruefterCommit -SHA256 $ErwarteterHash
# Ohne Netzwerk: vorhandene Kopie derselben Git-Referenz verwenden
. Invoke-DelaproERechnungDownloadAndInit -Ref $GepruefterCommit -SHA256 $ErwarteterHash -Offline
```

`-Ref` und `-SHA256` sind optional. Der Standard `master` ist veränderlich und sollte nicht ungeprüft in administrativen Produktionssitzungen ausgeführt werden. Der Bootstrap prüft die Syntax vor dem Laden; das ist keine Sicherheitsprüfung. Das Skript wird im Benutzerprofil zwischengespeichert, nicht im aktuellen Arbeitsverzeichnis. Bei Downloadfehler wird nicht stillschweigend eine alte Kopie geladen.

## Ohne DelaproInstall

```powershell
. .\DLPERechnung.PS1
# Java 21 muss bereits installiert sein; JAVA_HOME oder PATH setzen
Initialize-ERechnung -InstallMissing -Verbose
```

Java wird über DelaproInstall (falls geladen), JAVA_HOME, PATH oder typische Corretto-Installationspfade gefunden. Die Prüfwerkzeuge laufen in eigenen Prozessen. Die veraPDF-Umgebung wird für den Aufruf temporär gesetzt. Bereits installierte Java-Versionen werden nicht automatisch aktualisiert. Bei mehreren Java-Versionen ist die ausgewählte Installation vorab zu kontrollieren.

## Prüfen

```powershell
# PDF/A automatisch erkennen oder Profil explizit vorgeben
$xml = Invoke-VeraPDFCheck 'C:\Temp\Dokument.pdf'
$pdf = Invoke-VeraPDFCheck 'C:\Temp\Dokument.pdf' -Flavour 2b -Detailed
$pdf.IsValid

# ZUGFeRD / Factur-X: Mustang, PDF/A-3 und extrahierbare CII-XML
$zf = Invoke-ZUGFeRDCheck 'C:\Temp\Rechnung.pdf' -ReportDirectory C:\Temp\Reports
$zf | Select-Object IsValid, Format, Profile, DeclaredVersion, VersionFamily, XmpVersion, XmpProfile, PdfAProfile, MustangValid, XRechnungValid

# XRechnung (UBL oder CII): offizieller KoSIT-Prüfsatz
$xr = Invoke-XRechnungCheck 'C:\Temp\XRechnung.xml' -ReportDirectory C:\Temp\Reports
$xr | Select-Object IsValid, Profile, Syntax, DeclaredVersion, XRechnungRulesVersion, ConfigurationVersion, Scenario
$xr.Messages | Format-Table -Wrap
if ($xr.HtmlReportPath) { Invoke-Item $xr.HtmlReportPath }

# Automatische Weiterleitung: PDF -> ZUGFeRD; XRechnung-XML -> KoSIT;
# sonstige XML -> Mustang (nicht jede XML ist eine E-Rechnung)
$r = Invoke-ERechnungCheck 'C:\Temp\Rechnung.xml'
$r.IsValid

# Nur Mustang, ohne unabhängige PDF/A- bzw. KoSIT-Prüfung
Invoke-MustangCheck 'C:\Temp\factur-x.xml'

# Nur Profilerkennung (keine Konformitätsaussage)
Get-ERechnungInformation 'C:\Temp\Rechnung.pdf'
Get-ERechnungInformation 'C:\Temp\XRechnung.xml'

# XML aus PDF extrahieren
Export-ZUGFeRDXml 'C:\Temp\Rechnung.pdf' 'C:\Temp\factur-x.xml'
```

Für ein PDF mit XRechnung-Profil führt `Invoke-ZUGFeRDCheck` zusätzlich KoSIT auf der extrahierten XML aus. Das ist eine technische Prüfung; ob ein Empfänger den hybriden PDF-Container akzeptiert, ist separat zu klären. `Invoke-XRechnungCheck` erwartet eine XML-Datei. Ein bloßes EN16931-Fallback-Szenario von KoSIT gilt nicht als XRechnung-Erfolg. Die automatische Erkennung ist eine Routing-Hilfe; mit `-Format XRechnung`, `-Format ZUGFeRD` oder `-Format Mustang` kann das Prüfziel explizit bestimmt werden.

## Profil und Version

| Eigenschaft | Bedeutung |
|---|---|
| `Format` | XRechnung, ZUGFeRD/Factur-X, ZUGFeRD, EN16931 oder Unknown |
| `Profile` | z.B. BASIC, BASIC WL, MINIMUM, EN 16931, EXTENDED, XRECHNUNG, XRECHNUNG EXTENSION, XRECHNUNG CVD |
| `Syntax` | UBL oder CII |
| `GuidelineID` | Originale Spezifikationskennung (BT-24); bei UBL CustomizationID |
| `DeclaredVersion` | Im Dokument erkennbare Kennung, nicht zwingend eine exakte Release-Version |
| `VersionSource` | Quelle der Versionsangabe |
| `ExactReleaseVersion` | Bewusst leer, wenn keine eindeutige Release-Version bewiesen werden kann |
| `Information.VersionFamily` | Soweit erkennbar, Zuordnung zur ZUGFeRD/Factur-X-Familie |
| `Information.CvdVersion` | Deklarierte CVD-Version, falls vorhanden |
| `XmpVersion`, `XmpProfile` | PDF-XMP-Metadaten, soweit vorhanden |
| `XRechnungRulesVersion` | Version des installierten XRechnung-Regelpakets (z.B. 3.0.2) |
| `ConfigurationVersion` | Veröffentlichungsdatum des KoSIT-Konfigurationspakets |
| `Version` | Version der verwendeten Validatorsoftware (Mustang, KoSIT, veraPDF) |

Beispiel: XRechnung 3.0.2 verwendet häufig die Dokumentkennung `xrechnung_3.0`. Das Dokument verrät dann nur `3.0`; die Prüfregeln können `3.0.2` sein. Ebenso verwenden viele ZUGFeRD-2.x-/Factur-X-Releases dieselben Guideline-IDs und XMP-Kennungen. Die Erkennung erfindet daher keine Patchversion. `XmpVersion` und `XmpProfile` sind deklarierte Metadaten, keine Garantie der Konformität. Bei reiner EN16931-CII-XML ohne PDF-Metadaten wird keine spezielle ZUGFeRD-Version unterstellt. Unbekannte neue Kennungen werden ggf. erst nach einer Erweiterung erkannt; Originalkennungen stehen zur Diagnose bereit.

## Funktionen

| Funktion(en) | Zweck |
|---|---|
| `Initialize-ERechnung` | Status prüfen; optional installieren oder aktualisieren |
| `Get-VeraPDF`, `Test-VeraPDF`, `Install-VeraPDF`, `Update-VeraPDF` | veraPDF finden, starten, installieren, aktualisieren |
| `Invoke-VeraPDFCheck` | PDF/A bzw. PDF/UA; standardmäßig XML-Bericht, `-Detailed` für Objekt |
| `Get-MustangProject`, `Test-MustangProject`, `Install-MustangProject`, `Update-MustangProject` | Mustang verwalten |
| `Get-KoSITValidator`, `Test-KoSITValidator`, `Install-KoSITValidator`, `Update-KoSITValidator` | Validator + XRechnung-Konfiguration verwalten |
| `Invoke-MustangCheck` | Mustang-PDF/XML-Prüfung; Profil bei XML, Validatorbericht bei PDF |
| `Invoke-XRechnungCheck` | KoSIT-Prüfung (XML) |
| `Invoke-ZUGFeRDCheck` | Kombinierte Hybrid-PDF-Prüfung inkl. Metadaten |
| `Get-ERechnungInformation` | Dokumentkennung, Profil, Version und Syntax ermitteln |
| `Export-ZUGFeRDXml` | eingebettete XML extrahieren |
| `Invoke-ERechnungCheck` | einheitlicher Einstieg |

`Invoke-VeraPDFCheck` gibt ohne `-Detailed` weiterhin das XML-Dokument aus (nicht zusätzlich den XML-Text). Die kombinierte Prüfung und XRechnung liefern strukturierte Objekte mit `IsValid`. Ein fachlicher Prüffehler liefert nach Möglichkeit `False` mit Bericht; fehlende Programme, nicht auswertbare Reports und sonstige technische Fehler werfen eine Exception. Produktionscode muss beide Fälle behandeln. `IsValid=True` ist keine steuerliche, kaufmännische oder rechtliche Freigabe und prüft nicht die visuelle Übereinstimmung von PDF und XML. Die Profile MINIMUM und BASIC WL werden nicht pauschal als EN16931-konforme E-Rechnungen eingestuft.

## Installation, Updates und Ablage

Standardmäßig `%LOCALAPPDATA%\Delapro\ERechnung` mit `Mustang`, `KoSIT`, `veraPDF` und `Scripts`. Vorhandenes `%USERPROFILE%\veraPDF` wird als Fallback erkannt, sodass eine bestehende funktionierende Installation nicht erneut installiert werden muss. Mustang/KoSIT unterstützen `-InstallPath` als alternativen gemeinsamen Stamm; veraPDF unterstützt `-VeraPDFPath` als konkretes Installationsverzeichnis. Für Updates standardmäßig die versionsbezogenen Pfade verwenden.

```powershell
Initialize-ERechnung -Update -Verbose
# Alternativ einzeln
Update-VeraPDF -Verbose
Update-MustangProject -Verbose
Update-KoSITValidator -Verbose
```

Mustang und KoSIT verwenden die GitHub-API für stabile Releases; `Install-MustangProject -ReleaseTag`, `Install-KoSITValidator -ValidatorTag -ConfigurationTag` erlauben die Auswahl bestimmter Releases. `Get-*` wählt standardmäßig die höchste lokal gefundene Version (KoSIT: neuestes Konfigurationsdatum, dann Validatorversion), nicht zwingend das gerade installierte ältere Release. Für reproduzierbare Prüfungen separates Installationsverzeichnis je freigegebener Kombination verwenden. veraPDF verwendet den offiziellen stabilen Installer und ermittelt dessen Version aus dem Dateinamen. Updates von veraPDF laden das Installerarchiv auch dann, wenn dessen Version bereits installiert ist. Ältere Installationen bleiben erhalten. Unvollständige Installationen ggf. manuell überprüfen und entfernen.

GitHub-Dateigröße und bereitgestellter SHA256-Digest werden geprüft; wenn kein Digest angeboten wird, erfolgt nur die Größenprüfung mit Warnung. veraPDF-Downloads erfolgen per HTTPS; die vom Projekt angebotene [GPG-Signaturprüfung](https://docs.verapdf.org/install/) ist nicht automatisiert. Dies ist kein vollständig abgesicherter Software-Lieferkettenprozess. Für Produktionsfreigaben Releases, Signaturen und Hashes unabhängig verifizieren. Java-Prozesse haben ein Zeitlimit; direkte veraPDF-Batchaufrufe derzeit nicht. Bestimmte cmd.exe-Sonderzeichen in PDF-Pfaden werden vorsorglich abgewiesen. Die Rechnung selbst wird nicht an Online-Dienste übertragen; JVM und Validatoren sollten beim Verarbeiten nicht vertrauenswürdiger Dokumente mit eingeschränkten Rechten, nach Möglichkeit isoliert und ohne Netzwerkausgang laufen. Berichte können vertrauliche Rechnungsdaten enthalten.

## Tests

```powershell
.\tests\Smoke.Tests.PS1
```

Die Offline-Smoke-Tests prüfen die PowerShell-Syntax, die Erkennung von UBL/CII/XMP und das Ablehnen von DTDs. Die GitHub-Workflowdatei führt diese Tests unter Windows PowerShell 5.1 und PowerShell 7 aus. Zusätzlich ist vor Veröffentlichung ein Integrationstest mit den realen Werkzeugen nötig. Siehe [`tests/INTEGRATION.md`](tests/INTEGRATION.md). Der initiale Entwurf wurde nicht in einer Windows-PowerShell ausgeführt; die Tests sind mitgeliefert, aber nicht als erfolgreich ausgeführt ausgewiesen.

## Lizenz

Apache License 2.0 für den eigenen Repository-Code, siehe [LICENSE](LICENSE). Fremdsoftware wird separat von den Originalprojekten heruntergeladen und behält ihre eigene Lizenz. Siehe [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md). Copyright-Inhaber in `NOTICE` vor Veröffentlichung bestätigen.

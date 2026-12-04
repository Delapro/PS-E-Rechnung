# Online-Integrationstests

Die Dateien `.github/workflows/integration.yml` und `tests/Integration.Tests.PS1`
ins bestehende Repository übernehmen. Der bisherige Offline-Workflow bleibt unverändert.

Der neue Workflow läuft unter Windows mit PowerShell 7 und Amazon Corretto 21,
bei relevanten Änderungen, manuell und montags (05:23 UTC). Er installiert die
Prüfprogramme über die Funktionen des ausgecheckten PS-E-Rechnung-Skripts, ohne
Cache und ohne DelaproInstall. Java selbst liefert `actions/setup-java`.

Lokal (Windows, Java 21 bereits installiert):

```powershell
.\tests\Integration.Tests.PS1 -Verbose
.\tests\Integration.Tests.PS1 -SkipInstall -ReportDirectory C:\Temp\ERechnung-Reports
```

Ohne `-SkipInstall` wird `Initialize-ERechnung -InstallMissing` aufgerufen.
Vorhandene funktionierende Installationen werden lokal wiederverwendet.
Die Tests verändern keine Original-Testdatei; Negativbeispiele entstehen als Kopien.

Testdaten (einzelne Dateien, keine vollständigen Repository-Downloads):

- veraPDF: https://github.com/veraPDF/veraPDF-corpus, zwei PDF/A-1b-Fälle aus dem
  eigenen Exit-Code-Test https://github.com/veraPDF/veraPDF-apps/blob/integration/tests/exit-status.sh
- Mustang: https://github.com/ZUGFeRD/corpus, `ZUGFeRDv2/correct/Mustangproject/MustangGnuaccountingBeispielRE-20201121_508.pdf`.
- KoSIT: https://github.com/itplr-kosit/xrechnung-testsuite, Release `v2026-01-31`, Fall 01.01a in UBL und CII.

Die Referenzen für veraPDF und Mustang stehen standardmäßig auf `master`, die
XRechnung-Testsuite auf einem festen Tag. Für reproduzierbare Läufe können die
Parameter `-VeraCorpusRef`, `-MustangCorpusRef`, `-XRechnungTestsRef` auf geprüfte
Commit-SHAs gesetzt werden. Die Download-URLs und SHA256-Hashes werden protokolliert.
Validator-Releases werden auf frischen Runnern gemäß den vorhandenen Installationsfunktionen dynamisch bestimmt.
Ein künftiger Release kann deshalb auch ohne Änderung am eigenen Code einen Fehler sichtbar machen.

Die GitHub-Action lädt Prüfberichte, Versionsinformationen, Testergebnisse und
Fixture-Hashes als Artifact hoch (7 Tage Aufbewahrung). Nur öffentlich verfügbare
Testdaten verwenden, keine echten Kundenrechnungen. Drittanbieter-Testdateien werden
nicht ins Repository eingecheckt. Lokal bleibt das Berichtsverzeichnis bestehen.

Der Workflow prüft die eigenständige Installation, nicht die Java-Installation aus
DelaproInstall, den Bootstrap oder die Windows-PowerShell-5.1-Integration.

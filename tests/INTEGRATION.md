# Integrationstest vor Veröffentlichung

Ziel: Windows 11, PowerShell 5.1 und 7, Java 21. In einem Testbenutzerprofil, nicht auf einem produktiven Rechnungsserver ausführen.

1. `tests/Smoke.Tests.PS1` ausführen; GitHub Actions muss für beide Shells erfolgreich sein.
2. `. .\PS-E-Rechnung.PS1`; `Initialize-ERechnung -InstallMissing -Verbose`. Alle drei Statuswerte müssen True sein. Erneut aufrufen und sicherstellen, dass vorhandene Werkzeuge nicht neu installiert werden. Auch bestehendes `%USERPROFILE%\veraPDF` testen.
3. Original-Testdateien aus folgenden Sammlungen laden, nicht in dieses Repo übernehmen:
   - https://github.com/veraPDF/veraPDF-corpus
   - https://github.com/ZUGFeRD/corpus
   - https://github.com/itplr-kosit/xrechnung-testsuite
4. Gültige und absichtlich ungültige PDF/A-3b-Dokumente mit `Invoke-VeraPDFCheck -Detailed -Flavour 3b` prüfen. PDF/A-2b separat testen. Ergebnis mit Original-CLI vergleichen.
5. Gültige und ungültige ZUGFeRD-PDFs (BASIC, EN 16931, EXTENDED) mit `Invoke-ZUGFeRDCheck` testen. PDF ohne Rechnung, falsche XMP-Metadaten, fehlende XML und PDF/A-Verletzung dürfen nicht als gültige ZUGFeRD-Rechnung durchgehen.
6. KoSIT-Testsuite: gültige und ungültige UBL Invoice, UBL CreditNote und CII (Standard, Extension, CVD sofern vorhanden). `IsValid`, Szenario, `DeclaredVersion`, Regelversion, Fehler und HTML-Bericht mit Original-CLI vergleichen. Reine EN16931-Fallback-Szenarien dürfen nicht als XRechnung gelten.
7. Hybrid-PDF mit XRechnung-Profil testen: Mustang + PDF/A + KoSIT müssen erfolgreich sein; fachlich ungültige eingebettete XRechnung muss scheitern.
8. Extraktion in neues Verzeichnis; vorhandene Zieldatei muss ohne `-Force` geschützt sein. Pfade mit Leerzeichen und Umlauten testen, außerdem sehr lange Pfade und gesperrte Dateien.
9. Update mit jeweils neuesten stabilen Original-Releases und anschließend erneuter Prüfung. KoSIT-Engine und Regelpaket als Kombination testen. Fehlende/defekte Downloads, GitHub-Rate-Limit, Java nicht gefunden und fehlende PDF-Datei müssen als technische Fehler erkennbar sein.
10. Bootstrap nach Einbau in DelaproInstall in einer frischen Sitzung prüfen: Funktionen müssen nach `. Invoke-DelaproERechnungDownloadAndInit` verfügbar bleiben. `-Offline` und falschen SHA256 testen. Alte Funktionen erst danach entfernen.

Keine der obigen Integrationsprüfungen gilt allein durch die Bereitstellung dieses Plans als durchgeführt.

# Windows setup

`Favenio.Setup.exe` contains the complete Windows bundle. It installs offline for the current Windows user under `%LOCALAPPDATA%\Favenio`. The installer creates Start menu shortcuts for Favenio and Favenio Quick by default. Explorer offers both searches when you right-click a folder or the background of an open folder. On Windows 11 these commands are under **Show more options**. You can deselect either integration during setup.

To upgrade, run a newer setup. The current program directory and version are registered under the Favenio entry in **Installed apps**. Use that entry to uninstall. Settings, files you added, and files you changed are kept. An older version stays available while its program files are in use. Close the relevant processes and run setup again to remove their original program files.

Before the first manual installation and when the Windows runtime terms change, setup shows the terms for review and asks for acceptance. The language comes from `FAVENIO_LANG` (`en` or `de`) or the Windows display language. `--lang en` and `--lang de` override this choice.

## Windows-Setup

`Favenio.Setup.exe` enthält das vollständige Windows-Paket. Es installiert ohne Internetverbindung für das aktuelle Windows-Konto unter `%LOCALAPPDATA%\Favenio`. Standardmäßig richtet Setup Startmenü-Verknüpfungen für Favenio und die Schnellsuche ein. Im Explorer stehen beide Suchen im Kontextmenü eines Ordners und seines Hintergrunds bereit. Unter Windows 11 finden Sie sie unter **Weitere Optionen anzeigen**. Beide Integrationen lassen sich im Setup abwählen.

Für ein Update starten Sie ein neueres Setup. Den aktuellen Programmordner und die Versionsnummer trägt Setup beim Favenio-Eintrag unter **Installierte Apps** ein. Dort können Sie Favenio deinstallieren. Einstellungen, hinzugefügte und geänderte Dateien bleiben erhalten. Eine ältere Version bleibt verfügbar, solange Programmdateien verwendet werden. Schließen Sie die betreffenden Prozesse und starten Sie Setup erneut, um die ursprünglichen Programmdateien zu entfernen.

Vor der ersten manuellen Installation und bei geänderten Bedingungen für die Windows-Laufzeit zeigt Setup diese Bedingungen an und fragt nach der Zustimmung. Die Sprache folgt `FAVENIO_LANG` (`de` oder `en`) oder der Windows-Anzeigesprache. `--lang de` und `--lang en` übersteuern diese Einstellung.

## Build and verification

Use .NET 10 on Windows and the same bundle ZIP distributed for portable use. It contains `Favenio.exe`, `FavenioQuick.exe`, `favenio-cli.exe`, `engine/favenio.py`, `python/python.exe`, `LICENSE`, and the associated runtime files. Build for the same architecture as the bundle.

```powershell
dotnet publish windows/Setup/Favenio.Setup.csproj -c Release -r win-arm64 --self-contained true -p:PayloadZip=C:\build\Favenio-portable.zip -p:ProductVersion=0.75.0 -o C:\build\setup
```

Use `win-x64` for the x64 bundle. Build two setups with increasing product versions and run the test in a disposable Windows user account without preexisting Favenio artifacts. The optional portable ZIP must match the upgrade setup.

```powershell
windows/Setup/Test-Setup.ps1 -Setup C:\build\v1\Favenio.Setup.exe -Upgrade C:\build\v2\Favenio.Setup.exe -PortableZip C:\build\v2\Favenio-portable.zip
```

`install --silent` accepts `--start-menu`, `--no-start-menu`, `--explorer`, and `--no-explorer`. Omitted switches keep the selections from the installed version. An updater can require the installed predecessor and the version packaged in the setup with `install --silent --update-from <installed> --update-to <target>`. Exit 0 means the install succeeded. Exit 1 indicates an error. For `uninstall --silent`, exit 2 means that removal is pending. The registered uninstaller can remove its own executable after it exits. If the uninstall entry remains after the relevant programs have closed, run it again.

`install --silent` akzeptiert `--start-menu`, `--no-start-menu`, `--explorer` und `--no-explorer`. Ohne diese Schalter übernimmt Setup die Auswahl der installierten Version. Ein Updateprogramm kann mit `install --silent --update-from <installiert> --update-to <ziel>` die erwartete Vorgängerversion und die im Setup enthaltene Version prüfen lassen. Status 0 meldet eine erfolgreiche Installation, 1 einen Fehler. Bei `uninstall --silent` bedeutet 2, dass die Entfernung noch aussteht. Der registrierte Deinstaller kann seine eigene Programmdatei nach Prozessende entfernen. Falls der Deinstallationseintrag nach dem Schließen der betroffenen Programme weiterhin vorhanden ist, starten Sie die Deinstallation erneut.

For updates, exit 3 requests consent. Run the same verified installer again
with the same version arguments and without `--silent`. Closing the dialog
without completing the update returns 4. The consent digest covers the
bilingual runtime terms before the license directory in the notices file.

Bei Updates fordert Status 3 die Zustimmung an. Dasselbe geprüfte Setup mit
denselben Versionsangaben und ohne `--silent` erneut starten. Beim Schließen
ohne abgeschlossenes Update meldet der Dialog Status 4. Der Hash der
Zustimmung umfasst die zweisprachigen Laufzeitbedingungen vor dem
Lizenzverzeichnis in der Hinweisdatei.

For recovery tests, publish the upgrade with `-p:DefineConstants=SETUP_TEST`
and pass `-TestInterruptions` to `Test-Setup.ps1`. Use a regular older setup
with equivalent runtime terms, for example 0.76.0. Never distribute the test build.

Für Wiederanlauftests das Upgrade mit `-p:DefineConstants=SETUP_TEST` bauen
und `Test-Setup.ps1` mit `-TestInterruptions` aufrufen. Als Vorgänger ein
reguläres Setup mit denselben Laufzeitbedingungen verwenden, etwa 0.76.0.
Den Testbuild nicht verteilen.

Parts of this installer are adapted from the Windows setup for Poor Man’s Text by Daniel Müller. The [WTFPL 2 and the original project notice](LICENSE.PoorMansText.txt) are included in the setup. The [redistribution terms for Windows runtime components](../THIRD-PARTY-NOTICES.txt) are embedded separately.

# CHRONOS

Ein kompaktes Flutter-Tool, das **Arbeitszeiten aus Timetac (CSV)** mit **Outlook-Terminen (.ics)** und **GitLab-Commits** zusammenführt und daraus **Jira-Worklogs** erzeugt – exakt gesplittet nach Meetings, Pausen, Arztterminen und optional per Commit erkannten Tickets.

---

## Features

### Datenimport

- **CSV-Import (Timetac)**
  - Spalten frei konfigurierbar (Beginn, Ende, Dauer, Pausen gesamt & Einzelintervalle)
  - Ganztägige Homeoffice-Standardblöcke werden ignoriert – es zählen die echten „Kommen/Gehen"-Buchungen
  - Wochenenden ohne Arbeit/Abwesenheit werden in der Vorschau ausgeblendet

- **Outlook-Import (.ics)**
  - Berücksichtigt nur **aktive Meetings**: nicht „CANCELLED", nicht „FREE/TENTATIVE/OOF", mit Teilnehmern
  - Eigener Teilnahme-Status muss **ACCEPTED** oder **NEEDS-ACTION** sein
  - All-day „Urlaub/Feiertag/Krank/Abwesend" → Outlook wird für diesen Tag ignoriert
  - Meetings > 10 h oder über Mitternacht → ignoriert
  - Überlappungen werden nur bei **echter Überlappung** gemerged
  - Meeting-Titel erscheint in geplanten Worklogs: `Meeting – <Summary>`

- **GitLab-Commit-Routing (optional)**
  - Liest Commits aus mehreren Projekten per **Personal Access Token**
  - Filtert auf Author/Committer-E-Mail(s)
  - Erkanntes Ticketpräfix am **Beginn** der Commit-Message: `KEY-123` oder `[KEY-123]`
  - **Restzeit** (Arbeitszeit minus Meetings) zählt zum Ticket des nächsten Commits am selben Tag
  - Nach dem letzten Commit des Tages geht es mit dessen Ticket weiter, an Tagen ohne Commits mit dem letzten davor

### Worklog-Generierung

- **Ablauf**: Daten laden (auch ein ganzes Jahr) → **Berechnen** → **Durcharbeiten** → Monat wählen → **Buchen**
  - Karten je Monat und Tag zeigen, was offen, zu prüfen oder schon gebucht ist
  - Der gewählte Monat, die Woche oder der Tag wird gezeigt und gebucht, vorausgewählt ist der erste offene Monat
  - Das Buchen lässt sich anhalten und später fortsetzen, schon Gebuchtes wird übersprungen
  - Zu prüfen sind geratene Tickets (kein Commit an dem Tag), Titelvorschläge und Zeiten, die in Jira nur teilweise gebucht sind
- **Durcharbeiten**: eigenes Fenster, in dem gleichartige Einträge zusammenstehen, auch für das ganze Jahr
  - **Meetings** nach Titel: Ticket für alle Termine auf einmal ändern und als Regel merken
  - **Arbeit** nach Ticket: geratene Tickets gesammelt bestätigen oder ändern
  - **Kein Meeting?**: Termine, die ein Keyword aussortiert hat, mit einem Klick doch als Meeting zählen
  - Für Tage ohne Commits schlägt Chronos Tickets vor, die du um diesen Tag in Jira bearbeitet hast
- **Zwischenstand**: Was noch nicht gebucht ist, bleibt samt Änderungen auch nach einem Neustart erhalten
- **Keine Jira-Mails**: Beobachter der Tickets werden über Buchungen nicht benachrichtigt, sofern Jira das zulässt
- **Meeting-Ticket** und **Fallback-Ticket** definierbar
- **Ticket-Picker** in der Worklog-Vorschau: Ticket pro Zeile wechseln via Suche nach Key oder Titel
- **Bezahlte Nichtarbeitszeit** (Arzttermine) wird erkannt und als Info angezeigt, aber nicht gebucht
- Ganztägige bezahlte Nichtarbeitszeit wird automatisch ausgeblendet

### Delta-Modus

- **Intelligente Duplikaterkennung**: Vergleicht geplante Worklogs mit bereits vorhandenen Jira-Einträgen
- **Überlappungserkennung**: Markiert Worklogs, die zeitlich mit existierenden Einträgen kollidieren
- **Visuelle Kennzeichnung**:
  - 🟢 Grün = Neuer Worklog (wird gebucht)
  - 🟡 Gelb = Überlappung mit bestehendem Eintrag
  - 🔴 Rot = Duplikat (bereits vorhanden)
- **Schutz vor Doppelbuchungen**: Duplikate und Überlappungen werden beim Buchen automatisch übersprungen

### Meeting-Regeln

- **Automatische Ticket-Zuweisung** basierend auf Meeting-Titel
- Regeln in den Settings konfigurierbar: `Pattern → Ticket-Key`
- Beispiel: `Daily` → `SCRUM-1`, `1:1` → `MGMT-5`
- Pattern-Matching ist case-insensitive
- In Anführungszeichen (`"Daily"`) gilt eine Regel nur für genau diesen Titel und hat Vorrang

### Titel-Ersetzungsregeln

- **Vorschläge für Meeting-Titel**: Ersetzt wird nur, was du in den geplanten Worklogs auswählst
- Eine Auswahl gilt für alle Termine mit demselben Titel
- Trigger-Wort und mögliche Ersetzungen konfigurierbar
- Originaltitel bleibt für Referenz erhalten

### Worklog-Verwaltung

- **Worklogs löschen**: Kalenderansicht zum gezielten Löschen von Jira-Worklogs
  - Monatsnavigation mit Picker
  - Farbige Markierung: Tage mit Worklogs und ausgewählte Tage
  - Bulk-Delete für ausgewählte Zeiträume
  - Bestätigungsdialog mit Zusammenfassung

### Zeitvergleich

- **Timetac ↔ Jira Abgleich**: Vergleicht gebuchte Jira-Zeiten mit Timetac-Daten
- Nach dem Berechnen gilt er für den gewählten Monat, die Woche oder den Tag
- Erkennt Differenzen bei:
  - Arbeitsbeginn / Arbeitsende
  - Pausenzeiten
  - Netto-Arbeitszeit
- **Automatische Anpassungsvorschläge** für Jira-Worklogs

### Settings

- **Import/Export**: Einstellungen als JSON sichern und wiederherstellen
- **Tabs**: Jira, Timetac, GitLab, Meeting-Regeln, Titel-Ersetzung
- **Live-Status-Icons** pro Tab zeigen Verbindungsstatus

---

## Installation

### Voraussetzungen
- Flutter ≥ 3.41 (stable)
- Dart ≥ 3.11
- macOS/Windows/Linux mit Git
- (Windows) Visual Studio Build Tools für Desktop-Build

```bash
flutter --version
git clone <dein-repo>
cd TimetacOutlookToJira
flutter pub get
flutter run -d windows   # oder macos / linux
```

> **Hinweis (Windows):** `PathExistsException … .plugin_symlinks/file_picker` ⇒ `flutter clean` oder Ordner `windows/flutter/ephemeral/.plugin_symlinks` löschen, dann `flutter pub get`.

---

## Quick Start

1. **CSV laden** → „Timetac CSV laden"  
2. **Kalender laden** → „Aus Outlook laden" (oder „Outlook .ics laden")  
3. **Zeitraum wählen**  
4. In **Einstellungen** Meeting- & Fallback-Ticket setzen und speichern  
5. **Berechnen**  
6. **Durcharbeiten** → Meetings und Tickets gesammelt prüfen, einzelne Zeilen über den **Ticket-Picker** ändern  
7. **Buchen (Jira)**

---

## Anleitungen

### Timetac CSV-Datei bekommen

1. Öffne Timetac  
2. Wechsle zum Tab **„Stundenabrechnung"**  
3. Gib **Start- und Enddatum** ein für den gewünschten Zeitraum  
4. Klicke auf **„Aktualisieren"**  
5. Klicke rechts auf **„Exportieren als CSV-Datei"**  
6. Im Dialog auf **„Herunterladen"** klicken  
7. In der App auf **„Neueste aus Downloads"** klicken (oder die Datei über „Timetac CSV laden" wählen)

### Outlook-Kalender laden

Unter Windows genügt **„Aus Outlook laden"**. Chronos liest dann die Termine im Zeitraum der geladenen CSV direkt aus dem klassischen Outlook. Es muss installiert, aber nicht geöffnet sein. Beim ersten Mal in „Outlook (classic)“ mit dem Firmenkonto anmelden (der Assistent kann sich „Outlook 2016“ nennen) und warten, bis alle Ordner geladen sind.

### Alternative: Outlook ICS-Datei bekommen (Outlook Classic)

**Wichtig: Outlook Classic verwenden.**

1. Outlook (**Classic**) öffnen  
2. Links auf den **Kalender**-Tab wechseln  
3. Oben auf **„Datei"** klicken  
4. Links **„Kalender speichern"** auswählen  
5. Unten auf **„Weitere Optionen"** klicken  
6. Bei **Datumsbereich** „Datum angeben…" auswählen  
7. Bei **Detail** „Alle Details" auswählen  
8. Bei **Erweitert** „>> Einblenden" klicken  
9. **„Details von als privat markierten Elementen einschließen"** aktivieren  
10. Mit **„OK"** bestätigen und Datei speichern  
11. ICS-Datei in der App importieren

---

## Einstellungen

### Jira
- **Base URL**: `https://<tenant>.atlassian.net` (ohne Slash am Ende)
- **E-Mail**, **API Token** (Link zum Token-Portal in Settings)
- **Meeting-Ticket** und **Fallback-Ticket**

### Timetac (CSV)
- **Delimiter** (`;`), **Header vorhanden** ✓/✗
- Spalten: Beschreibung, Datum, Beginn, Ende, Dauer, Gesamtpause, Pausen-Ranges
- **Nicht-Meeting-Hinweise**: Editierbare Liste (homeoffice, focus, reise, etc.). Mit `!` am Anfang zählt ein Termin mit genau diesem Titel trotzdem als Meeting

### GitLab (optional)
- **Base URL**, **PRIVATE-TOKEN**
- **Projekte** aus einer Liste auswählen: alle, in denen du Mitglied bist, zuerst jene, an denen du im letzten Jahr gearbeitet hast. Andere Projekte lassen sich über ID oder Pfad (`gruppe/projekt`) hinzufügen
- **Author E-Mail**(s) zum Filtern

### Meeting-Regeln
- Pattern-basierte Ticket-Zuweisung für Meetings
- Mehrere Regeln möglich, erste Treffer gewinnt

### Titel-Ersetzung
- Trigger-Wörter mit alternativen Titeln
- Auswahl in den geplanten Worklogs

---

## Bedienlogik im Detail

1. **Arbeitsfenster** je Tag aus CSV, Nichtleistung und Pausen werden abgezogen
2. **Meetings** aus ICS werden gefiltert und in die Arbeitsfenster geschnitten → Meeting-Drafts
3. **Arzttermine** aus BNA (sofern kein KT/FT/UT/ZA) werden wie Pausen behandelt
4. **Reststücke** werden mit GitLab-Commits pro Ticket segmentiert
5. **Delta-Modus** vergleicht mit bestehenden Jira-Worklogs und markiert Duplikate/Überlappungen
6. **Ticket-Picker** kann das Ticket eines Drafts überschreiben

---

## Datenschutz

- CSV/ICS/Commits/Summaries bleiben **lokal**
- Für Jira-Buchung werden nur notwendige Felder übertragen
- GitLab/Jira-Tokens liegen lokal; unter Windows verschlüsselt für das angemeldete Benutzerkonto
- Der Zwischenstand (mit Meeting-Titeln) liegt ebenfalls lokal, unter Windows verschlüsselt, und wird gelöscht, sobald alles gebucht ist
- Der Einstellungs-Export enthält keine Tokens

---

## Entwicklung

### Tests ausführen

```bash
flutter test
```

Die Test-Suite umfasst:
- **Models**: TimeRange, TimetacRow, SettingsModel, MeetingRule
- **CSV-Parser**: Delimiter, Datumsformate, Quoted Fields
- **ICS-Parser**: RRULE-Expansion, EXDATE, Filterung
- **TimeComparisonService**: Zeitvergleich, Toleranzen
- **JiraAdjustmentService**: Worklog-Anpassungen, Pausen-Splitting

### Build & Release

```bash
# Windows
flutter build windows

# macOS
flutter build macos

# Linux
flutter build linux
```

Artefakt liegt unter `build/<platform>/…`.

---

## Lizenz

Privat, zur internen Verwendung

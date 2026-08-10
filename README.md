# 75_Zendure.pm

FHEM-Modul für **Zendure SolarFlow**-Geräte (z. B. **SolarFlow 800 Pro 2**) – liest Batterie-/Wechselrichterdaten und steuert AC-Laden/-Entladen direkt über die lokale, unauthentifizierte **zenSDK REST-API** des Geräts. Kein Cloud-Account, kein Login, keine externen CPAN-Module außer `JSON` (meist vorhanden).

> Getestet mit: **SolarFlow 800 Pro 2**
> Basiert auf der offiziellen Dokumentation [Zendure/zenSDK](https://github.com/Zendure/zenSDK) und Community-Erfahrungen aus dem [iobroker-Forum](https://forum.iobroker.net/topic/82263/) sowie dem Projekt [ems-solarflow-api-control](https://github.com/basecubedev/ems-solarflow-api-control) (dort wird die 800 Pro 2 explizit als "Validated" gegen genau diese lokale API geführt).

---

## Inhalt

- [Funktionsweise](#funktionsweise)
- [Voraussetzungen](#voraussetzungen)
- [Lokale API am Gerät aktivieren](#lokale-api-am-gerät-aktivieren)
- [Installation](#installation)
- [Einrichtung](#einrichtung)
- [Attribute](#attribute)
- [Set-Befehle](#set-befehle)
- [Get-Befehle](#get-befehle)
- [Readings](#readings)
- [Praxis-Hinweise (verifiziert an einer SolarFlow 800 Pro 2)](#praxis-hinweise-verifiziert-an-einer-solarflow-800-pro-2)
- [Automatisierung: AC-Laden/-Entladen an die Plenticore-Batterie koppeln](#automatisierung-ac-laden-entladen-an-die-plenticore-batterie-koppeln)
- [Funktioniert es wirklich?](#funktioniert-es-wirklich)
- [Webapp](#webapp)
- [Hintergrund: API-Flow](#hintergrund-api-flow)
- [Bekannte Einschränkungen](#bekannte-einschränkungen)

---

## Funktionsweise

Das Modul verbindet sich direkt mit dem **internen HTTP-Server** des Zendure-Geräts im Heimnetz. Die API ist unauthentifiziert (kein Login, kein Token) – Sicherheit entsteht ausschließlich dadurch, dass sie nur im lokalen LAN erreichbar ist.

```
GET  /properties/report   → alle aktuellen Werte (Readings)
POST /properties/write    → Eigenschaften setzen (z. B. acMode, inputLimit)
```

Die Seriennummer (`sn`), die jeder Schreibbefehl benötigt, wird automatisch aus der ersten erfolgreichen Antwort übernommen – keine manuelle Eingabe nötig.

---

## Voraussetzungen

- FHEM ab Version 6.x
- Perl-Modul `JSON` (meist vorhanden, sonst: `apt install libjson-perl`)
- `HttpUtils` (FHEM-intern, immer vorhanden)
- Zendure SolarFlow-Gerät im lokalen Netzwerk mit aktivierter lokaler API (siehe unten)
- **Empfehlung:** feste IP-Adresse per DHCP-Reservierung im Router. Die mDNS-Erkennung des Geräts ist laut mehreren Community-Berichten unzuverlässig – eine feste IP erspart Ärger.

---

## Lokale API am Gerät aktivieren

Laut Zendure-Release-Notes ist die lokale HTTP-API ab einem bestimmten Firmware-Stand **standardmäßig deaktiviert** (Vorgabe EN 18031). Aktivierung in der Zendure-App:

1. In der Zendure-App zum Gerät → **Einstellungen → Integrationen/HEMS** navigieren.
2. Einen beliebigen HEMS-Eintrag **hinzufügen** (z. B. einen Dummy-Eintrag).
3. Den Dialog wieder **verlassen/schließen** (das Hinzufügen selbst löst die Aktivierung der lokalen API aus, ein tatsächlich aktiver HEMS-Eintrag ist nicht nötig).
4. Optional den HEMS-Eintrag danach wieder entfernen – die lokale API bleibt aktiv.

Die genaue Beschriftung kann je App-Version leicht abweichen; das Prinzip "HEMS hinzufügen → wieder verlassen" ist aber in mehreren Foren übereinstimmend bestätigt.

Danach ist die IP-Adresse per Router (DHCP-Client-Liste) oder mDNS zu ermitteln:

```bash
# macOS
dns-sd -B _zendure._tcp
# Linux
avahi-browse -r _zendure._tcp
```

Test per curl:

```bash
curl -s http://<geraet-ip>/properties/report | head
```

---

## Installation

1. `75_Zendure.pm` in das FHEM-Modulverzeichnis kopieren:

```bash
cp 75_Zendure.pm /opt/fhem/FHEM/
```

2. FHEM neu starten oder das Modul laden:

```
reload 75_Zendure
```

3. *(Optional)* Webapp installieren:

```bash
cp -r www/zendure /opt/fhem/www/
```

---

## Einrichtung

```
define SolarFlow Zendure 192.168.178.50
attr SolarFlow interval 30
attr SolarFlow alias SolarFlow 800 Pro 2
attr SolarFlow room 90_System_PvAnlage
attr SolarFlow group Energie
attr SolarFlow stateFormat state

# Nur die relevanten Readings loggen - das Gerät liefert ~70 Properties,
# überwiegend Konstanten. Voraussetzung: am DbLog-Device muss
# "DbLogSelectionMode Exclude/Include" gesetzt sein, sonst wirkt die
# Positivliste nicht und es wird gar nichts geloggt (siehe Praxis-Hinweise).
attr SolarFlow DbLogExclude .*
attr SolarFlow DbLogInclude electricLevel,acMode,inputLimit,outputLimit,gridInputPower,outputHomePower,outputPackPower,packInputPower,solarInputPower,socSet_pct,minSoc_pct,Temp_Enclosure,is_error,pack\d+_soc,pack\d+_temp,pack\d+_power

# Leistungslimits nur ins RAM schreiben, schont den Flash-Speicher.
# Wer die Automatik unten nutzt, kann das weglassen - deren Wächter setzt
# es selbst und stellt es nach einem firmwareseitigen Rücksetzen wieder her.
# set SolarFlow smartMode 1
```

Die Seriennummer wird beim ersten Poll automatisch erkannt (Internal `SN`). Falls das aus irgendeinem Grund nicht funktioniert (z. B. Gerät beim ersten Start nicht erreichbar), kann sie manuell gesetzt werden:

```
set SolarFlow sn WOB1NHMAMXXXXX3
```

---

## Attribute

| Attribut | Standard | Beschreibung |
|---|---|---|
| `interval` | `30` | Abfrage-Intervall in Sekunden (Minimum: `5` – kürzere Intervalle destabilisieren laut Community-Berichten den kleinen Webserver des Geräts) |
| `port` | `80` | HTTP-Port des Geräts |
| `disable` | `0` | `1` = alle Abfragen deaktivieren |
| `disabledForIntervals` | – | Abfragen in Zeitbereichen deaktivieren, z. B. `23:00-06:00` |

---

## Set-Befehle

| Befehl | Beschreibung |
|---|---|
| `update` | Sofortigen Datenabruf anstoßen |
| `chargeAC <Watt>` | Batterie über AC/Netz mit der angegebenen Leistung laden (setzt `acMode=1`, `inputLimit=<Watt>`, `outputLimit=0`) |
| `dischargeAC <Watt>` | Batterie über AC in Richtung Haus/Netz mit der angegebenen Leistung entladen (setzt `acMode=2`, `outputLimit=<Watt>`, `inputLimit=0`) |
| `stop` | AC-Laden/-Entladen stoppen (`inputLimit=0`, `outputLimit=0`) |
| `socSet <70-100>` | Ziel-Ladezustand **in Prozent** (das Modul rechnet in die Geräteeinheit um, siehe unten) |
| `minSoc <0-50>` | Minimaler Ladezustand **in Prozent** |
| `gridReverse <0\|1\|2>` | Netzeinspeisungs-/Rückfluss-Steuerung |
| `smartMode <0\|1>` | `1` = `inputLimit`/`outputLimit` werden nur ins RAM geschrieben (empfohlen bei häufigen Automatisierungs-Schreibvorgängen), `0` = Flash |
| `sn <Seriennummer>` | Seriennummer manuell setzen (nur falls Auto-Erkennung fehlschlägt) |
| `raw <json>` | Beliebige Eigenschaften schreiben, z. B. `{"acMode":2,"outputLimit":300}` |

**Wichtig:** Ein Wert wird nur dann tatsächlich per HTTP an das Gerät geschrieben, wenn er sich vom zuletzt bekannten Reading unterscheidet. Automatisierungen können also bei jedem Durchlauf einfach den gewünschten Zielzustand setzen (z. B. `set SolarFlow chargeAC 800`), ohne dass bei unverändertem Zustand unnötige HTTP-Aufrufe oder Flash-Schreibvorgänge entstehen.

⚠️ Laut Community-Auswertung wird `acMode` bei jeder Änderung auf den Flash-Speicher geschrieben – auch mit `smartMode=1`. Zu häufiges Umschalten zwischen Laden/Entladen sollte daher vermieden werden (siehe [Automatisierungsbeispiel](#automatisierung-ac-laden-entladen-an-die-plenticore-batterie-koppeln) mit Hysterese).

---

## Get-Befehle

| Befehl | Beschreibung |
|---|---|
| `update` | Sofortigen Datenabruf anstoßen |
| `raw` | Letzte rohe JSON-Antwort von `/properties/report` (zum Debuggen) |

---

## Readings

Alle von `/properties/report` gelieferten Eigenschaften werden 1:1 als Readings übernommen (Namen entsprechen exakt der [Zendure-Property-Referenz](https://github.com/Zendure/zenSDK/blob/main/docs/en_properties.md)), u. a.:

| Reading | Einheit | Beschreibung |
|---|---|---|
| `electricLevel` | % | Ladezustand (SoC, Durchschnitt aller Packs) |
| `acMode` / `acMode_text` | – | 1=Laden / 2=Entladen |
| `packState` / `packState_text` | – | 0=Standby / 1=Laden / 2=Entladen |
| `inputLimit` | W | Aktuelles AC-Ladelimit |
| `outputLimit` | W | Aktuelles AC-Entladelimit |
| `outputHomePower` | W | Leistung Richtung Haus |
| `gridInputPower` | W | Leistung vom Netz |
| `solarInputPower` | W | PV-Eingangsleistung gesamt |
| `packInputPower` | W | Entladeleistung der Batterie |
| `outputPackPower` | W | Ladeleistung der Batterie |
| `socSet` / `minSoc` | 0,1 % | Ziel- / Minimal-SoC, **Rohwert** des Geräts (`1000` = 100 %) |
| `socSet_pct` / `minSoc_pct` | % | Ziel- / Minimal-SoC in Prozent – **diese** in Dashboards und DbLog verwenden |
| `BatVolt` / `BatVolt_V` | 0,01 V / V | Batteriespannung (Rohwert / umgerechnet) |
| `gridReverse` / `gridStandard` | – | Rückfluss- / Länder-Einstellung |
| `chargeMaxLimit` / `inverseMaxPower` | W | Geräteseitige Maximalwerte |
| `hyperTmp` / `Temp_Enclosure` | 0,1 K / °C | Gehäusetemperatur (Rohwert / umgerechnet) |
| `pack<n>_soc / _power / _voltage / _current / _temp / _state / _state_text` | – | Werte je Batterie-Pack |
| `packCount` | – | Anzahl erkannter Batterie-Packs |
| `lastUpdate` / `lastWrite` | – | Zeitstempel |

---

## Praxis-Hinweise (verifiziert an einer SolarFlow 800 Pro 2)

### Einheiten: die offizielle Doku stimmt nicht überall

Ein echtes Gerät weicht in drei Punkten von der zenSDK-Property-Referenz ab. Das Modul rechnet das um; wer die **Rohwerte** direkt auswertet, muss es selbst tun:

| Property | Doku sagt | Gerät liefert tatsächlich | Beispiel |
|---|---|---|---|
| `socSet` | `%`, 70–100 | **0,1 %** | `1000` = 100 % |
| `minSoc` | `%`, 0–50 | **0,1 %** | `100` = 10 % |
| `totalVol` (Pack) | `V` | **0,01 V** | `5110` = 51,10 V |

Der Fehler bei `socSet`/`minSoc` ist heikel: Ein naives `socSet 95` schreibt auf so einem Gerät **9,5 %**. Deshalb erwartet `set socSet`/`set minSoc` hier **Prozent** und rechnet in die Geräteeinheit um. Die Skalierung wird aus den gemeldeten Werten erkannt (ein Prozentwert kann nie über 100 liegen), Firmwares mit echten Prozentwerten funktionieren also unverändert.

Bestätigt wird die Spannungs-Skalierung durch das Gerät selbst: `BatVolt` (dokumentiert als 0,01 V) meldete `5124`, `totalVol` des Packs `5110` – beide beschreiben dieselben ~51 V. Gegenrechnung: 51,10 V × 9,3 A = 475 W, exakt die gemeldete Pack-Leistung.

### DbLog: nicht alles mitloggen

Das Gerät liefert ~70 Properties. Bei `interval 30` sind das rund **200.000 DbLog-Zeilen pro Tag** – die meisten davon Konstanten wie `gridStandard`, `factoryModeState` oder `bindstate`.

Eine Positivliste braucht **drei** Attribute, nicht nur `DbLogInclude`:

```
attr DBLOG      DbLogSelectionMode Exclude/Include
attr SolarFlow  DbLogExclude .*
attr SolarFlow  DbLogInclude electricLevel,acMode,inputLimit,outputLimit,gridInputPower,outputHomePower,outputPackPower,packInputPower,solarInputPower,socSet_pct,minSoc_pct,Temp_Enclosure,is_error,pack\d+_soc,pack\d+_temp,pack\d+_power
```

**`DbLogSelectionMode` ist der entscheidende Teil** und wird am *DbLog-Device* gesetzt, nicht am Zendure-Device. Ohne dieses Attribut greift der Standardwert `Exclude`, und in diesem Modus wird `DbLogInclude` laut Doku „nicht berücksichtigt".

⚠️ Die Kombination `DbLogExclude .*` + `DbLogInclude <Liste>` **scheitert dann stumm**: `.*` schließt alles aus, die Positivliste wird nie ausgewertet, und das Device loggt **gar nichts** – ohne Fehlermeldung im Log. Einmal prüfen, ob der Modus gesetzt ist (im FHEM-Eingabefeld):

```
{ AttrVal("DBLOG", "DbLogSelectionMode", "NICHT GESETZT -> Default 'Exclude' -> Positivlisten wirkungslos!") }
```

Und ob tatsächlich Daten ankommen:

```
get DBLOG - - 2026-08-09_00:00:00 2026-08-10_23:59:59 SolarFlow:electricLevel
```

Die drei Modi (verifiziert in `93_DbLog.pm`):

| Modus | Verhalten |
|---|---|
| `Exclude` (Default) | Alles außer `DbLogExclude` wird geloggt. `DbLogInclude` wird ignoriert. |
| `Include` | Nur `DbLogInclude` zählt – **und der Regex im DEF des DbLog-Devices wird ebenfalls ignoriert**. Betrifft *alle* Quell-Devices: solche ohne `DbLogInclude` loggen dann nichts mehr. Für eine bestehende Installation gefährlich. |
| `Exclude/Include` | Wie `Exclude`, aber beide Attribute werden geprüft: was `DbLogExclude` ausschließt, kann `DbLogInclude` wieder einschließen. |

`Exclude/Include` ist rückwärtskompatibel: Für Devices ohne `DbLogExclude` ändert sich nichts, und nur wo *beide* Attribute gesetzt sind, greift die neue Logik. Bestehendes Logging von Plenticore, KSEM & Co. bleibt also unberührt.

Zwei Details, die leicht Ärger machen:

- **Die Einträge sind Regexe und werden verankert geprüft** (`^…$` im Quellcode). `electricLevel` trifft also genau dieses Reading – aber `pack1_soc` muss ausgeschrieben oder als `pack\d+_soc` formuliert werden. Kommagetrennt, nicht leerzeichengetrennt.
- **`:MinInterval` bremst wechselnde Werte nicht.** Ein Eintrag wird nur übersprungen, wenn das Intervall noch nicht abgelaufen ist **und der Wert unverändert** ist. Um die ständig wechselnden Leistungswerte wirklich zu drosseln, braucht es `:force`:

  ```
  # Leistungen höchstens alle 60 s, auch wenn sie sich ändern
  attr SolarFlow DbLogInclude electricLevel,gridInputPower:60:force,outputHomePower:60:force,outputPackPower:60:force
  ```

Alternativ ganz ohne Positivliste, direkt am Device – das ist die einfachste Maßnahme und wirkt sofort:

```
attr SolarFlow event-on-change-reading .*
```

Damit erzeugen die vielen konstanten Properties überhaupt keine Events mehr und landen folglich nicht in der Datenbank. Wer für Plots trotzdem regelmäßige Stützpunkte braucht, ergänzt `attr SolarFlow event-min-interval .*:900`.

Ein Hinweis noch: Das Reading `state` enthält `|` als Trennzeichen, was DbLog als `_ESC_` ablegt. Bei der Positivliste oben ist es ohnehin ausgeschlossen; sonst per `DbLogExclude state`.

### Weitere Beobachtungen

- **`smartMode` ist ab Werk `0`** – also Flash-Schreibzugriffe bei jeder Limit-Änderung. Für den Automatikbetrieb `set SolarFlow smartMode 1` setzen; das [Notify-Beispiel](#umsetzung) enthält dafür einen Wächter, der den Wert auch nach einem firmwareseitigen Rücksetzen wieder herstellt.
- **Das Gerät behält das Gegenlimit stehen:** Beim Laden meldete es `inputLimit=500` *und* `outputLimit=200`. Der Betriebsmodus ergibt sich daher aus `acMode` **plus** dem passenden Limit – nicht aus `acMode` allein. Modul und Webapp berücksichtigen das; eigene Auswertungen sollten es auch tun.
- **`remainOutTime`** kann unbrauchbare Werte liefern (beobachtet: `17220` Minuten = 12 Tage, während das Gerät lud). Die Webapp blendet solche Werte aus.
- **Nicht dokumentierte Properties** wie `socCompSwitch`, `phaseSwitch`, `Fanmode`, `Fanspeed`, `gridOffMode`, `lampSwitch`, `batCalTime` oder `solarPower3`/`solarPower4` erscheinen automatisch als Readings, da alle Properties 1:1 übernommen werden.
- **`hyperTmp` ist ebenfalls in 0,1 Kelvin** – wie die dokumentierte Pack-Temperatur, obwohl die Referenz für `hyperTmp` keine Einheit angibt. Nachgewiesen an zwei Messpunkten:

  | Rohwert | `/100` | `(x − 2731) / 10` |
  |---|---|---|
  | `hyperTmp` 3111 | 31,11 °C | **38,0 °C** |
  | `hyperTmp` 3121 | 31,21 °C | **39,0 °C** |
  | `maxTemp` 3011 (dokumentiert 0,1 K) | – | 28,0 °C |
  | `maxTemp` 3031 (dokumentiert 0,1 K) | – | 30,0 °C |

  Alle vier Werte erfüllen exakt `Rohwert = °C × 10 + 2731`. Bei einer 0,01-°C-Kodierung wäre `(Rohwert − 2731)` nur mit Wahrscheinlichkeit 1:10 pro Messpunkt ein Vielfaches von 10 – und `/100` ergäbe 31,11 / 31,21 °C, also Bruchteile, die kein Sensor liefert. Auch die Absolutwerte passen: Gehäuse 38–39 °C bei 30 °C Zelltemperatur und ~400 W Wandlung ist normale Eigenerwärmung, 31,2 °C hieße praktisch verlustfrei.

  Es gibt Feldberichte über Geräte, die `5000` für 50 °C melden (also 0,01 °C). In 0,1 Kelvin wären das 226,9 °C, deshalb fällt das Modul auf `/100` zurück, sobald der Kelvin-Wert außerhalb von −20…100 °C landet. Beide Gerätevarianten liefern damit korrekte Werte; der Rohwert bleibt als Reading `hyperTmp` erhalten.

---

## Automatisierung: AC-Laden/-Entladen an die Plenticore-Batterie koppeln

### Die Regel

- **Laden** nur wenn: Plenticore-Batterie **voll** *und* **Netzeinspeisung** vorhanden
- **Entladen** nur wenn: Plenticore-Batterie **leer** *und* **Netzbezug** vorhanden

Der SoC allein genügt **nicht**. Wäre die Hausbatterie voll, käme aber gerade keine PV-Leistung (z. B. abends oder bei einer Wolke), würde das SolarFlow sonst mit **Netzstrom** geladen – genau das soll die Netzrichtung als zweite Bedingung verhindern. Umgekehrt beim Entladen: ohne Netzbezug würde das SolarFlow seine Energie ins Netz verschenken.

### Die Rückkopplung, die man dabei beachten muss

Sobald das SolarFlow mit 800 W aus AC lädt, sind diese 800 W selbst Hausverbrauch – die Einspeisung sinkt entsprechend, im Zweifel bis in den Netzbezug. Eine feste Ladeleistung würde deshalb genau den Fehler produzieren, den man vermeiden will.

Die Lösung: Die Leistung wird **auf den tatsächlichen Überschuss geregelt**, wobei der Eigenanteil des SolarFlow zurückgerechnet wird:

```
verfügbarer Überschuss = aktuelle Einspeisung + laufende AC-Ladeleistung − Reserve
zu deckender Bezug     = aktueller Netzbezug   + laufende AC-Entladeleistung
```

Damit ist Laden aus dem Netz **strukturell unmöglich**: Ist der Überschuss null oder negativ, ergibt die Rechnung einen Wert unter der Mindestleistung, und es wird gestoppt statt geladen.

### Umsetzung

Die Logik gehört bewusst **nicht** in das Zendure-Modul (das bleibt ein reines, wiederverwendbares Geräte-I/O-Modul). Für ~30 Zeilen Logik ist eine Funktion in `99_myUtils.pm` der saubere Weg – im Gegensatz zu einem inline-`notify` entfällt damit das lästige Verdoppeln aller Semikolons (`;;`).

In `/opt/fhem/FHEM/99_myUtils.pm` vor das abschließende `1;` einfügen. Die Logik ist in drei Teile getrennt, damit die Entscheidung nachvollziehbar und ohne echte Hardware prüfbar bleibt – siehe [Funktioniert es wirklich?](#funktioniert-es-wirklich):

```perl
################################################################################
# Zendure SolarFlow <-> Kostal Plenticore Kopplung
#
# Laden nur wenn Hausbatterie voll UND Netzeinspeisung,
# Entladen nur wenn Hausbatterie leer UND Netzbezug.
#
# Aufgeteilt in drei Teile, damit die Entscheidung nachvollziehbar und ohne
# echte Hardware testbar bleibt:
#   ZendureAutoConfig  - Schwellwerte an einer Stelle
#   ZendureAutoDecide  - reine Logik, keine Seiteneffekte
#   ZendureAutoControl - liest Istwerte, protokolliert, schreibt
#   ZendureAutoTest    - Selbsttest fuer die FHEM-Kommandozeile
################################################################################

sub ZendureAutoConfig {
    return {
        zd         => "SolarFlow",                 # Zendure-Device
        plenti     => "Plenticore_Wechselrichter", # Plenticore-Device
        log        => "Zendure_Auto",              # Dummy fuer die Nachvollziehbarkeit

        fullEnter  => 95,   # ab diesem Plenticore-SoC gilt die Hausbatterie als voll
        fullExit   => 90,   # darunter: Laden beenden (Hysterese)
        emptyEnter => 10,   # ab diesem Plenticore-SoC gilt sie als leer
        emptyExit  => 15,   # darueber: Entladen beenden (Hysterese)

        reserve    => 100,  # W Einspeise-Reserve, die nie verplant wird
        minPower   => 100,  # W - darunter lohnt sich Laden/Entladen nicht
        maxCharge  => 800,  # W max. AC-Ladeleistung
        maxDisch   => 800,  # W max. AC-Entladeleistung
        step       => 50,   # W Raster = Totband gegen dauerndes Nachregeln

        # Trockenlauf: entscheidet und protokolliert, schreibt aber nichts.
        # Umschalten zur Laufzeit:  setreading Zendure_Auto dryRun on|off
        dryRun     => (ReadingsVal("Zendure_Auto", "dryRun", "off") eq "on") ? 1 : 0,
    };
}

################################################################################
# Reine Entscheidungslogik - keine Readings, keine Schreibzugriffe.
# Eingabe: { soc, grid, mode, inLim, outLim }
# Rueckgabe: ($cmd, $watt, $reason)   $cmd: "" | stop | chargeAC | dischargeAC
################################################################################
sub ZendureAutoDecide {
    my ($in, $c) = @_;
    $c //= ZendureAutoConfig();

    # Laeuft das SolarFlow gerade? (acMode allein genuegt nicht - nach einem
    # "stop" bleibt der letzte Modus stehen, nur die Limits gehen auf 0)
    my $charging    = ($in->{mode} == 1 && $in->{inLim}  > 0) ? 1 : 0;
    my $discharging = ($in->{mode} == 2 && $in->{outLim} > 0) ? 1 : 0;

    # Eigenanteil des SolarFlow am Zaehlerwert herausrechnen: laufendes Laden
    # verringert die Einspeisung, laufendes Entladen verringert den Bezug.
    my $ownCharge = $charging    ? $in->{inLim}  : 0;
    my $ownDisch  = $discharging ? $in->{outLim} : 0;

    # Hysterese: einsteigen erst ab fullEnter/emptyEnter, aber solange aktiv
    # bis fullExit/emptyExit. Im Halteband wird weiter geregelt, damit auch
    # dort niemals Netzstrom gezogen wird.
    my $wantCharge = $charging    ? ($in->{soc} >= $c->{fullExit})  : ($in->{soc} >= $c->{fullEnter});
    my $wantDisch  = $discharging ? ($in->{soc} <= $c->{emptyExit}) : ($in->{soc} <= $c->{emptyEnter});

    if ($wantCharge) {
        my $surplus = $in->{grid} + $ownCharge - $c->{reserve};
        my $watt    = int($surplus / $c->{step}) * $c->{step};
        $watt       = $c->{maxCharge} if $watt > $c->{maxCharge};

        return ("chargeAC", $watt,
                sprintf("Hausbatterie voll (%d%%), %d W Ueberschuss verfuegbar",
                        $in->{soc}, $surplus))
            if $watt >= $c->{minPower};

        return ("stop", 0,
                sprintf("Hausbatterie voll (%d%%), aber nur %d W Ueberschuss "
                      . "(< %d W) - kein Laden aus dem Netz",
                        $in->{soc}, $surplus, $c->{minPower}));
    }

    if ($wantDisch) {
        my $need = -$in->{grid} + $ownDisch;
        my $watt = int($need / $c->{step}) * $c->{step};
        $watt    = $c->{maxDisch} if $watt > $c->{maxDisch};

        return ("dischargeAC", $watt,
                sprintf("Hausbatterie leer (%d%%), %d W Netzbezug zu decken",
                        $in->{soc}, $need))
            if $watt >= $c->{minPower};

        return ("stop", 0,
                sprintf("Hausbatterie leer (%d%%), aber nur %d W Bezug "
                      . "(< %d W) - nichts ans Netz verschenken",
                        $in->{soc}, $need, $c->{minPower}));
    }

    return ("stop", 0,
            sprintf("SoC %d%% ausserhalb der Schwellen (%d%%/%d%%) - beenden",
                    $in->{soc}, $c->{fullExit}, $c->{emptyExit}))
        if $charging || $discharging;

    return ("", 0,
            sprintf("SoC %d%% im Mittelband, SolarFlow inaktiv - nichts zu tun",
                    $in->{soc}));
}

################################################################################
# Aufgerufen vom notify. Liest Istwerte, protokolliert die Entscheidung und
# setzt sie um (ausser im Trockenlauf).
################################################################################
sub ZendureAutoControl {
    my $c  = ZendureAutoConfig();
    my $zd = $c->{zd};

    # smartMode-Waechter: die Firmware stellt den Wert laut Community-Berichten
    # gelegentlich selbst auf 0 zurueck, dann gingen die haeufigen Limit-
    # Aenderungen wieder in den Flash. Default 1 verhindert einen Schreibversuch,
    # solange das Reading noch fehlt. Steht er schon auf 1, ueberspringt das
    # Modul den unveraenderten Wert - es geht kein HTTP-Request raus.
    if (!$c->{dryRun} && ReadingsNum($zd, "smartMode", 1) == 0) {
        Log3($zd, 3, "ZendureAutoControl: smartMode war 0 - wird auf 1 gesetzt");
        fhem("set $zd smartMode 1");
    }

    my $in = {
        soc    => ReadingsNum($c->{plenti}, "Battery_SoC", 50),
        grid   => ReadingsNum($c->{plenti}, "Grid",         0),  # + Einspeisung, - Bezug
        mode   => ReadingsNum($zd, "acMode",      0),
        inLim  => ReadingsNum($zd, "inputLimit",  0),
        outLim => ReadingsNum($zd, "outputLimit", 0),
    };

    my ($cmd, $watt, $reason) = ZendureAutoDecide($in, $c);

    my $action = $cmd eq ""     ? "keine Aktion"
               : $cmd eq "stop" ? "stop"
               :                  "$cmd $watt";

    Log3($zd, 4, sprintf("ZendureAutoControl: SoC=%d%% Netz=%+dW "
                       . "(SolarFlow in=%dW out=%dW) -> %s%s | %s",
            $in->{soc}, $in->{grid}, $in->{inLim}, $in->{outLim},
            $action, ($c->{dryRun} ? " [TROCKENLAUF]" : ""), $reason));

    # Entscheidung im Dummy ablegen: im Webinterface sichtbar, per DbLog
    # aufzeichenbar und damit im Nachhinein pruefbar.
    my $lg = $defs{$c->{log}};
    if ($lg) {
        readingsBeginUpdate($lg);
        readingsBulkUpdate($lg, "plenticoreSoc", $in->{soc});
        readingsBulkUpdate($lg, "gridPower",     $in->{grid});
        readingsBulkUpdate($lg, "runningIn",     $in->{inLim});
        readingsBulkUpdate($lg, "runningOut",    $in->{outLim});
        readingsBulkUpdate($lg, "decision",      $action);
        readingsBulkUpdate($lg, "reason",        $reason);
        readingsBulkUpdate($lg, "dryRun",        $c->{dryRun} ? "on" : "off");
        readingsBulkUpdate($lg, "state",
            sprintf("%s (SoC %d%%, Netz %+dW)%s",
                    $action, $in->{soc}, $in->{grid},
                    $c->{dryRun} ? " [Trockenlauf]" : ""));
        readingsEndUpdate($lg, 1);
    }

    return if $c->{dryRun};
    return if $cmd eq "";
    fhem("set $zd $action");
    return;
}

################################################################################
# Selbsttest fuer die FHEM-Kommandozeile:  { ZendureAutoTest() }
# Spielt feste Szenarien gegen die EIGENEN Schwellwerte und zeigt, was die
# Regelung entscheiden wuerde. Schreibt nichts und liest keine Readings.
################################################################################
sub ZendureAutoTest {
    my $c = ZendureAutoConfig();

    my @cases = (
        # SoC, Netz,  acMode, inLim, outLim,  was hier passieren MUSS
        [ 97,  -400,  1,   0,   0, "Stopp: voll, aber Netzbezug -> kein Netzladen" ],
        [ 97,     0,  1,   0,   0, "Stopp: voll, keine Einspeisung"                ],
        [ 97,   150,  1,   0,   0, "Stopp: voll, Ueberschuss unter Reserve+Minimum" ],
        [ 97,   900,  0,   0,   0, "Laden: voll, reichlich Ueberschuss"            ],
        [ 97,   100,  1, 800,   0, "Laden 800: eingeschwungen, kein Schreibzugriff" ],
        [ 97,  -300,  1, 800,   0, "Laden gedrosselt statt Netzstrom zu ziehen"    ],
        [ 93,   100,  1, 800,   0, "Laden: Halteband, laeuft weiter"               ],
        [ 93,  -900,  1, 800,   0, "Stopp: Halteband, PV wirklich weg"             ],
        [ 88,   900,  1, 800,   0, "Stopp: Hausbatterie nicht mehr voll"           ],
        [  8,  -600,  0,   0,   0, "Entladen: leer, Netzbezug decken"              ],
        [  8,     0,  2,   0, 600, "Entladen 600: eingeschwungen"                  ],
        [  8,   400,  2,   0, 600, "Entladen gedrosselt: Last gesunken"            ],
        [  8,   500,  0,   0,   0, "Stopp: leer, aber Einspeisung"                 ],
        [ 13,  -600,  2,   0, 600, "Entladen: Halteband, laeuft weiter"            ],
        [ 18,  -600,  2,   0, 600, "Stopp: Halteband verlassen"                    ],
        [ 50,   900,  1, 800,   0, "Stopp: weder voll noch leer"                   ],
        [ 50,   900,  0,   0,   0, "keine Aktion: nichts aktiv"                    ],
    );

    my $out = sprintf(
        "Konfiguration: %s <- %s\n"
      . "voll ab %d%% (aus unter %d%%) | leer ab %d%% (aus ueber %d%%)\n"
      . "Reserve %d W | Minimum %d W | max %d W laden / %d W entladen | Raster %d W\n"
      . "Trockenlauf: %s\n\n",
        $c->{zd}, $c->{plenti},
        $c->{fullEnter}, $c->{fullExit}, $c->{emptyEnter}, $c->{emptyExit},
        $c->{reserve}, $c->{minPower}, $c->{maxCharge}, $c->{maxDisch}, $c->{step},
        $c->{dryRun} ? "AN - es wird nichts geschrieben" : "aus - Befehle gehen ans Geraet");

    $out .= sprintf("%-5s %-7s %-15s %-18s %s\n",
                    "SoC", "Netz", "laeuft mit", "Entscheidung", "Erwartung");
    $out .= ("-" x 108) . "\n";

    for my $t (@cases) {
        my ($soc, $grid, $mode, $inl, $outl, $note) = @$t;
        my ($cmd, $watt) = ZendureAutoDecide(
            { soc => $soc, grid => $grid, mode => $mode,
              inLim => $inl, outLim => $outl }, $c);

        my $running = ($mode == 1 && $inl  > 0) ? "Laden $inl W"
                    : ($mode == 2 && $outl > 0) ? "Entladen $outl W" : "-";
        my $dec = $cmd eq "" ? "keine Aktion" : $cmd eq "stop" ? "stop" : "$cmd $watt";

        $out .= sprintf("%-5s %-7s %-15s %-18s %s\n",
                        "$soc%", sprintf("%+d W", $grid), $running, $dec, $note);
    }

    $out .= "\nDie Spalte 'Entscheidung' muss zur Spalte 'Erwartung' passen.\n"
          . "Weicht etwas ab, stimmen die Schwellwerte in ZendureAutoConfig nicht.\n";

    $out .= "\n" . ZendureAutoCheckLimits($c);
    return $out;
}

################################################################################
# Plausibilitaetspruefung der Entlade-Schwellen gegen die Entladegrenze der
# Hausbatterie (Plenticore Battery:MinSoc).
#
# Die Hausbatterie wird nie unter ihre MinSoc entladen. Liegt emptyEnter auf
# oder unter diesem Wert, wird die Schwelle nie erreicht und das SolarFlow
# entlaedt niemals - ohne jede Fehlermeldung. Das ist der unangenehmste
# Fehlerfall der ganzen Regelung, deshalb wird er hier explizit geprueft.
################################################################################
sub ZendureAutoCheckLimits {
    my ($c) = @_;
    $c //= ZendureAutoConfig();

    my $raw = ReadingsVal($c->{plenti}, "setting_Battery_MinSoc", undef);
    my $out = "Entladegrenze der Hausbatterie:\n";

    if (!defined $raw || $raw !~ /^-?\d+(?:\.\d+)?$/) {
        return $out
             . sprintf("  unbekannt. Einmal 'get %s settings' ausfuehren, danach\n"
                     . "  steht sie im Reading setting_Battery_MinSoc und wird hier geprueft.\n",
                       $c->{plenti});
    }

    my $min = $raw + 0;
    $out .= sprintf("  Plenticore MinSoc = %g %%   |   emptyEnter = %d %%, emptyExit = %d %%\n",
                    $min, $c->{emptyEnter}, $c->{emptyExit});

    if ($c->{emptyEnter} <= $min) {
        $out .= sprintf("  *** FEHLER: Die Hausbatterie geht nie unter %g %%, die Schwelle\n"
                      . "      emptyEnter (%d %%) wird also nie erreicht - das SolarFlow\n"
                      . "      wuerde NIEMALS entladen. emptyEnter deutlich ueber %g %% setzen.\n",
                        $min, $c->{emptyEnter}, $min);
    }
    elsif ($c->{emptyEnter} - $min < 3) {
        $out .= sprintf("  Warnung: nur %g Prozentpunkte Abstand zur Entladegrenze. Bei\n"
                      . "      gerundeten SoC-Werten kann die Schwelle knapp verpasst werden -\n"
                      . "      3 bis 5 Punkte Abstand sind sicherer.\n",
                        $c->{emptyEnter} - $min);
    }
    else {
        $out .= sprintf("  OK: %g Prozentpunkte Abstand - die Schwelle wird erreicht.\n",
                        $c->{emptyEnter} - $min);
    }

    if ($c->{emptyExit} <= $min) {
        $out .= sprintf("  *** FEHLER: emptyExit (%d %%) liegt auf oder unter der Entladegrenze.\n"
                      . "      Der SoC ist immer >= %g %%, das Entladen wuerde also sofort\n"
                      . "      wieder beendet. emptyExit ueber %g %% setzen.\n",
                        $c->{emptyExit}, $min, $min);
    }

    if ($c->{emptyExit} <= $c->{emptyEnter}) {
        $out .= sprintf("  *** FEHLER: emptyExit (%d %%) muss ueber emptyEnter (%d %%) liegen,\n"
                      . "      sonst gibt es keine Hysterese und die Regelung pendelt.\n",
                        $c->{emptyExit}, $c->{emptyEnter});
    }
    if ($c->{fullExit} >= $c->{fullEnter}) {
        $out .= sprintf("  *** FEHLER: fullExit (%d %%) muss unter fullEnter (%d %%) liegen.\n",
                        $c->{fullExit}, $c->{fullEnter});
    }

    # Der Plenticore hebt den min. SoC in Zeitraeumen mit geringem Ertrag
    # selbsttaetig an ("um eine Tiefentladung zu vermeiden"). Der obige
    # Konfigurationswert ist dann nur die Untergrenze - der wirksame Boden kann
    # im Winter deutlich hoeher liegen und emptyEnter unerreichbar machen.
    my $dyn = ReadingsVal($c->{plenti}, "setting_Battery_DynamicSoc_Enable", undef);
    if (!defined $dyn) {
        # Wichtig: fehlendes Reading ist NICHT dasselbe wie "abgeschaltet".
        $out .= sprintf("\n  UNGEPRUEFT: Ob der Wechselrichter den min. SoC dynamisch anhebt,\n"
                      . "      ist unbekannt - das Reading setting_Battery_DynamicSoc_Enable\n"
                      . "      fehlt (liefert diese Firmware die Einstellung nicht?).\n"
                      . "      Hebt er die Entladegrenze bei geringem Ertrag ueber emptyEnter\n"
                      . "      (%d %%), entlaedt das SolarFlow im Winter nie mehr. Im Zweifel\n"
                      . "      Battery_SoC ueber die dunkle Jahreszeit beobachten.\n",
                        $c->{emptyEnter});
    }
    elsif ($dyn !~ /^(1|true|on)$/i) {
        $out .= sprintf("\n  Dynamische Anhebung des min. SoC: aus - die %g %% gelten dauerhaft.\n",
                        $min);
    }
    else {
        $out .= sprintf("\n  ACHTUNG: 'Dynamischer min. SoC' ist am Wechselrichter aktiv.\n"
                      . "      Der Plenticore hebt die Entladegrenze bei geringem Ertrag\n"
                      . "      selbsttaetig ueber die eingestellten %g %% an. Steigt sie ueber\n"
                      . "      emptyEnter (%d %%), entlaedt das SolarFlow im Winter nie mehr -\n"
                      . "      ohne Fehlermeldung. Gegenmittel: Reading Battery_SoC ueber\n"
                      . "      mehrere Wochen beobachten und emptyEnter ueber den hoechsten\n"
                      . "      dort auftretenden Boden legen, oder die dynamische Anhebung\n"
                      . "      am Wechselrichter abschalten.\n",
                        $min, $c->{emptyEnter});
    }

    # "Batterieentladung ab Netzbezug von (W)": unterhalb dieser Schwelle
    # entlaedt die Hausbatterie ueberhaupt nicht - auch wenn sie voll ist.
    my $mhc = ReadingsVal($c->{plenti}, "setting_Battery_MinHomeComsumption", undef);
    if (defined $mhc && $mhc =~ /^\d+(?:\.\d+)?$/ && $mhc > 0) {
        $out .= sprintf("\n  Hinweis: Die Hausbatterie entlaedt erst ab %g W Netzbezug\n"
                      . "      ('Batterieentladung ab Netzbezug von'). Eine ruhende\n"
                      . "      Hausbatterie bedeutet unterhalb dieser Schwelle also nicht,\n"
                      . "      dass sie leer ist.\n", $mhc);
    }

    return $out;
}
```

Danach `reload 99_myUtils` und das `notify` anlegen. Es reagiert sowohl auf den Ladezustand **als auch** auf die Netzleistung, da die Netzrichtung sich viel schneller ändert als der SoC:

```
define Zendure_AutoControl notify Plenticore_Wechselrichter:(Battery_SoC|Grid).* { ZendureAutoControl() }
```

Dazu einen Dummy, in dem die Regelung ihre Entscheidungen ablegt. Er ist optional – ohne ihn arbeitet die Regelung normal weiter –, macht aber jede Entscheidung im Webinterface sichtbar und für DbLog auswertbar:

```
define Zendure_Auto dummy
attr Zendure_Auto alias SolarFlow Automatik
attr Zendure_Auto room 90_System_PvAnlage
attr Zendure_Auto group Energie
attr Zendure_Auto stateFormat state
attr Zendure_Auto DbLogExclude .*
attr Zendure_Auto DbLogInclude decision,plenticoreSoc,gridPower
```

---

## Funktioniert es wirklich?

Vier Wege, von „sofort ohne Änderung" bis „vollständig durchgeprüft".

### 1. Selbsttest in der FHEM-Kommandozeile

Der schnellste Weg. Im Eingabefeld von FHEMWEB eingeben:

```
{ ZendureAutoTest() }
```

Das spielt 17 feste Szenarien gegen **Ihre** Schwellwerte und zeigt in einer Tabelle, was die Regelung jeweils entscheiden würde. Es wird nichts geschrieben und nichts gelesen – reine Logik. Die Spalte *Entscheidung* muss zur Spalte *Erwartung* passen:

```
SoC   Netz    laeuft mit      Entscheidung       Erwartung
------------------------------------------------------------------------------
97%   -400 W  -               stop               Stopp: voll, aber Netzbezug -> kein Netzladen
97%   +900 W  -               chargeAC 800       Laden: voll, reichlich Ueberschuss
97%   -300 W  Laden 800 W     chargeAC 400       Laden gedrosselt statt Netzstrom zu ziehen
93%   -900 W  Laden 800 W     stop               Stopp: Halteband, PV wirklich weg
 8%   -600 W  -               dischargeAC 600    Entladen: leer, Netzbezug decken
 8%   +500 W  -               stop               Stopp: leer, aber Einspeisung
50%   +900 W  -               keine Aktion       keine Aktion: nichts aktiv
```

Weicht etwas ab, stimmen die Schwellwerte in `ZendureAutoConfig` nicht – nicht die Logik.

Am Ende der Ausgabe steht zusätzlich eine **Plausibilitätsprüfung gegen die Entladegrenze der Hausbatterie** – siehe den nächsten Abschnitt, das ist die tückischste Fehlerquelle der ganzen Regelung.

### Die Entladegrenze der Hausbatterie beachten

Der Plenticore entlädt seine Batterie nie unter den eingestellten `Battery:MinSoc`. Liegt `emptyEnter` auf oder unter diesem Wert, wird die Schwelle **nie erreicht** – das SolarFlow würde niemals entladen, ohne jede Fehlermeldung. Nur die Hälfte der Automatik würde funktionieren, und das fiele erst nach Wochen auf.

| Plenticore `MinSoc` | tiefster erreichter SoC | `emptyEnter = 10 %` |
|---|---|---|
| 5 % | 5 % | ✅ wird durchlaufen, Entladen startet |
| 8 % | 8 % | ⚠️ nur 2 Punkte Abstand, knapp |
| 10 % | 10 % | ❌ genau auf der Schwelle, unzuverlässig |
| 15 % und höher | 15 % | ❌ **wird nie erreicht – SolarFlow entlädt nie** |

`ZendureAutoTest()` prüft das automatisch und meldet im Klartext:

```
Entladegrenze der Hausbatterie:
  Plenticore MinSoc = 5 %   |   emptyEnter = 10 %, emptyExit = 15 %
  OK: 5 Prozentpunkte Abstand - die Schwelle wird erreicht.
```

Damit die Prüfung greift, muss die Einstellung einmal vom Wechselrichter gelesen werden – das [Plenticore-Modul](https://github.com/eckonator/FHEM-Plenticore) legt sie dann im Reading `setting_Battery_MinSoc` ab:

```
get Plenticore_Wechselrichter settings
```

Fehlt das Reading, sagt der Selbsttest das ausdrücklich, statt stillschweigend „OK" zu melden. Geprüft werden außerdem `emptyExit > emptyEnter` und `fullExit < fullEnter` – verdrehte Schwellen würden die Hysterese aufheben.

**Faustregel:** `emptyEnter` mindestens 3–5 Prozentpunkte über `MinSoc`. Bei MinSoc 5 % passen die Standardwerte 10 % / 15 %.

### 2. Trockenlauf: entscheiden, ohne zu schalten

Zur Inbetriebnahme empfohlen. Die Regelung läuft mit echten Werten, protokolliert ihre Entscheidungen, schickt aber **keinen** Befehl ans Gerät:

```
setreading Zendure_Auto dryRun on
```

Jetzt einen Tag mitlaufen lassen und im Dummy verfolgen, ob die Entscheidungen zur Wetterlage passen. Wenn es stimmt, scharf schalten:

```
setreading Zendure_Auto dryRun off
```

Im Trockenlauf bleibt auch der smartMode-Wächter still, es wird also wirklich nichts geschrieben.

### 3. Die Entscheidung im Dummy nachlesen

Nach jedem Durchlauf steht in `Zendure_Auto`:

| Reading | Bedeutung |
|---|---|
| `state` | Kurzfassung, z. B. `chargeAC 400 (SoC 97%, Netz -300W)` |
| `decision` | Der Befehl: `chargeAC 400`, `stop` oder `keine Aktion` |
| `reason` | **Warum** – z. B. *„Hausbatterie voll (97 %), aber nur −500 W Überschuss (< 100 W) – kein Laden aus dem Netz"* |
| `plenticoreSoc` / `gridPower` | Die Eingangswerte, auf denen die Entscheidung beruht |
| `runningIn` / `runningOut` | Was das SolarFlow zu diesem Zeitpunkt tatsächlich tat |
| `dryRun` | `on` = es wurde nichts geschrieben |

`reason` ist der wichtigste Punkt: Es erklärt auch die Fälle, in denen die Regelung **absichtlich nichts** tut – sonst der verwirrendste Zustand.

### 4. Im FHEM-Log mitlesen

```
attr SolarFlow verbose 4
```

Dann steht pro Durchlauf eine vollständige Zeile im Log:

```
ZendureAutoControl: SoC=97% Netz=-300W (SolarFlow in=800W out=0W) -> chargeAC 400 | Hausbatterie voll (97%), 400 W Ueberschuss verfuegbar
```

Und das Modul selbst protokolliert, was es tatsächlich ans Gerät schickt – beziehungsweise dass es einen unveränderten Wert überspringt:

```
SolarFlow: WriteProperty - inputLimit=400
SolarFlow: WriteProperty - nothing changed, skipping HTTP call
```

Sehen Sie die zweite Zeile, arbeitet die Regelung korrekt: Sie bestätigt bei jedem Poll ihren Zielzustand, ohne das Gerät zu belasten. Danach `verbose` wieder entfernen, sonst füllt sich das Log.

### Ein Praxistest ohne Warten aufs Wetter

Die Automatik greift nur bei voller oder leerer Hausbatterie. Um sie sofort zu prüfen, ohne echte Bedingungen abzuwarten, senken Sie die Schwelle vorübergehend in `ZendureAutoConfig` auf den aktuellen Plenticore-SoC – etwa `fullEnter => 75`, `fullExit => 70`, wenn die Hausbatterie bei 80 % steht – und dann `reload 99_myUtils`. Bei Einspeisung muss das SolarFlow daraufhin zu laden beginnen. Anschließend die echten Werte wieder eintragen.

**Sofort prüfbar ist auch der umgekehrte Fall:** Steht die Plenticore-Batterie im Mittelband (z. B. 80 %) und das SolarFlow lädt noch aus einer manuellen Vorgabe, muss die Regelung es beim nächsten Durchlauf stoppen. Kontrolle:

```
{ ReadingsVal("SolarFlow","inputLimit","?") . " / " . ReadingsVal("SolarFlow","outputLimit","?") }
```

Beide Werte müssen auf `0` gehen, und `Zendure_Auto:reason` nennt den Grund.

### Verhalten in Beispielsituationen

Mit den Standardwerten oben (Reserve 100 W, min. 100 W, max. 800 W, Raster 50 W):

| Plenticore-SoC | Netz | SolarFlow läuft mit | → Ergebnis |
|---|---|---|---|
| 97 % | **−400 W Bezug** | – | **Stopp** – kein PV-Überschuss, es wird *kein* Netzstrom geladen |
| 97 % | 0 W | – | **Stopp** – nichts zu verteilen |
| 97 % | +150 W Einspeisung | – | **Stopp** – nach Reserve bleibt zu wenig für sinnvolles Laden |
| 97 % | +900 W Einspeisung | – | `chargeAC 800` – auf Gerätemaximum begrenzt |
| 97 % | +100 W Einspeisung | Laden 800 W | `chargeAC 800` – eingeschwungen, kein Schreibzugriff |
| 97 % | −300 W Bezug | Laden 800 W | `chargeAC 400` – **drosselt**, statt Netzstrom zu ziehen |
| 93 % | −900 W Bezug | Laden 800 W | **Stopp** – auch im Halteband wird geregelt |
| 88 % | +900 W Einspeisung | Laden 800 W | **Stopp** – Hausbatterie nicht mehr voll, sie hat Vorrang |
| 8 % | −600 W Bezug | – | `dischargeAC 600` – deckt genau den Bezug |
| 8 % | +400 W Einspeisung | Entladen 600 W | `dischargeAC 200` – drosselt, verschenkt nichts ans Netz |
| 8 % | +500 W Einspeisung | – | **Stopp** – kein Bezug, kein Grund zu entladen |
| 50 % | beliebig | Laden 800 W | **Stopp** – weder voll noch leer |
| 50 % | beliebig | – | *kein Befehl* – nichts zu tun |

### Warum das stabil läuft

- **Selbstkonsistente Regelung:** Lädt das SolarFlow mit 800 W und bleibt die Einspeisung bei 100 W, ergibt die Rechnung `100 + 800 − 100 = 800` – also wieder 800 W. Der Sollwert bestätigt sich selbst, statt zu pendeln. Bricht die PV-Leistung ein, wird heruntergeregelt statt Netzstrom gezogen.
- **Keine unnötigen Schreibzugriffe:** Das Modul schreibt einen Wert nur, wenn er sich vom letzten Reading unterscheidet. Das `notify` darf also bei jedem Poll denselben Zielwert setzen – bei unverändertem Zustand entsteht überhaupt kein HTTP-Aufruf. Das 50-W-Raster (`$step`) sorgt zusätzlich dafür, dass normales Flackern der Netzleistung keine Neuschreibung auslöst.
- **Flash-Schonung, dreifach abgesichert:** Die häufig nachgeregelten `inputLimit`/`outputLimit` landen mit `smartMode=1` nur im RAM. `acMode` wechselt ausschließlich beim Richtungswechsel, und die weit auseinanderliegenden Schwellen (95 % / 10 %) machen einen direkten Wechsel zwischen Laden und Entladen praktisch unmöglich. Der eingebaute **smartMode-Wächter** stellt zusätzlich sicher, dass die Schonung nicht unbemerkt wegfällt, falls die Firmware `smartMode` selbst zurücksetzt – er schlägt nur an, wenn der Wert tatsächlich auf `0` steht, und kostet ansonsten keinen einzigen HTTP-Aufruf.

Eine Einstellung noch einmalig setzen:

```
set SolarFlow gridReverse 2    # Einspeisung ins Netz verbieten (Nulleinspeisung)
```

> `gridReverse 2` ist beim Entladen wichtig: ohne die Sperre kann das SolarFlow überschüssige Leistung ins Netz abgeben, wenn der Hausverbrauch schneller sinkt als die Regelung nachzieht.

`smartMode` muss dagegen **nicht** manuell gesetzt werden – das übernimmt der Wächter beim ersten Durchlauf des `notify`.

### Variante mit dem Kostal Smart Energy Meter

Das Reading `Grid` des Plenticore ist ein **berechneter** Wert (`Inverter − HomeConsumption`). Wer den [KSEM](https://github.com/eckonator/FHEM-KSEM) einsetzt, hat mit dem Zähler am Netzanschlusspunkt die genauere Quelle – dann diese Zeile ersetzen:

```perl
    my $grid = ReadingsNum("KSEM", "Power_Export", 0)
             - ReadingsNum("KSEM", "Power_Import", 0);
```

und den `notify`-Trigger entsprechend erweitern:

```
define Zendure_AutoControl notify (Plenticore_Wechselrichter:Battery_SoC.*|KSEM:Power_(Im|Ex)port.*) { ZendureAutoControl() }
```

---

## Webapp

Unter `www/zendure/index.html` liegt eine vollständige Single-File-Webapp (keine Build-Schritte, keine lokalen Abhängigkeiten außer Chart.js vom CDN für den Verlaufs-Tab).

### Tab „Live"

- **Energie-Fluss-Diagramm** (SVG): Zeigt den Leistungsfluss zwischen Solar-Eingang, Netz (AC), SolarFlow, Haus und Batterie in Echtzeit – mit animierten Pfeilen je nach Flussrichtung
- **Wert-Karten**: Solar-Eingang, Netz (AC-Laden), Haus-Ausgang, Batterieleistung mit Ladezustandsbalken – inkl. Markierungen für `minSoc` und `socSet` direkt im Balken
- **Steuerung**: Segmentierte Auswahl **Laden / Stopp / Entladen** plus Leistungs-Slider mit Schnellwahl-Buttons. Das Maximum des Sliders wird aus den Gerätewerten `chargeMaxLimit` bzw. `inverseMaxPower` übernommen, statt fest verdrahtet zu sein. Ein Klick auf **Übernehmen** löst den passenden Set-Befehl aus (`chargeAC` / `dischargeAC` / `stop`)
- **Grenzwerte & Optionen** (aufklappbar): Ziel-SoC, Min-SoC und SmartMode (RAM/Flash) mit Bereichsprüfung vor dem Senden
- **Batterie-Packs** (aufklappbar): je Pack SoC-Balken, Leistung, Spannung, Strom und Temperatur – die Anzahl wird dynamisch aus `packCount` gerendert
- **Gerät & Status** (aufklappbar): Seriennummer, Produkt, IP, Gehäusetemperatur, Signalstärke, Netz-Standard und Einspeise-Einstellung in Klartext

### Tab „Verlauf"

Charts aus DbLog über 6 h / 24 h / 7 Tage / 30 Tage:

- Ladezustand + Lade-/Entladeleistung
- Solar-Eingang
- Netz-Eingang & Haus-Ausgang
- **Kopplung**: SolarFlow-SoC gegen Plenticore-Hausbatterie-SoC im selben Chart – damit lässt sich direkt nachvollziehen, ob die [Automatisierung](#automatisierung-ac-laden-entladen-an-die-plenticore-batterie-koppeln) wie gewünscht greift (nur sichtbar, wenn ein Plenticore-Device konfiguriert ist)

### Bedien-Details

- Sobald die Steuerung angefasst wird, überschreibt der 30-Sekunden-Poll die Eingabe **nicht** mehr (Hinweis „nicht übernommen"); erst nach *Übernehmen* synchronisiert die Ansicht wieder mit dem Gerät. Der Status-Chip oben zeigt dabei weiterhin den **tatsächlichen** Gerätezustand, nicht die Auswahl.
- Der Chip „Hausbatterie XX %" zeigt den Plenticore-Ladezustand als Kontext – also genau den Wert, auf den die Automatik reagiert – und färbt sich grün bei ≥ 95 % und rot bei ≤ 10 %.

### Webapp installieren

```bash
cp -r www/zendure /opt/fhem/www/
```

Aufruf im Browser:

```
http://<fhem-ip>:8083/fhem/www/zendure/index.html
```

Beim ersten Aufruf über das Einstellungs-Icon (⚙) konfigurieren:

- **FHEM URL**: z. B. `/fhem` (selber Host) oder `http://192.168.178.x:8083/fhem`
- **FHEM Device-Name**: `SolarFlow` (oder eigener Name)
- **Plenticore Device**: `Plenticore_Wechselrichter` (optional, für Kontext-Chip und Kopplungs-Chart)
- **DbLog Device-Name**: `DBLOG` (für den Verlaufs-Tab)

Die Einstellungen werden im Browser-`localStorage` gespeichert.

---

## Hintergrund: API-Flow

```
GET /properties/report
→ {
    "sn": "...", "product": "SolarFlow800Pro2",
    "properties": { "electricLevel": 55, "acMode": 1, "inputLimit": 800, ... },
    "packData": [ { "sn": "...", "socLevel": 55, "power": 400, ... }, ... ]
  }

POST /properties/write
Body: { "sn": "...", "properties": { "acMode": 2, "outputLimit": 500 } }
```

- `acMode`: `1` = Laden über AC (Netz → Batterie), `2` = Entladen über AC (Batterie → Haus/Netz)
- Beim Wechsel von Laden zu Entladen (und umgekehrt) muss laut Community jeweils das gegenläufige Limit auf `0` gesetzt werden (macht das Modul automatisch: `chargeAC` setzt `outputLimit=0`, `dischargeAC` setzt `inputLimit=0`)
- `smartMode=1`: `inputLimit`/`outputLimit` werden nur ins RAM geschrieben (kein Flash-Verschleiß bei häufigen Automatisierungs-Updates); `acMode`-Wechsel selbst schreiben laut Community-Tests trotzdem in den Flash

Quellen: [Zendure/zenSDK](https://github.com/Zendure/zenSDK), [docs/en_properties.md](https://github.com/Zendure/zenSDK/blob/main/docs/en_properties.md), [docs/openapi.yaml](https://github.com/Zendure/zenSDK/blob/main/docs/openapi.yaml), [iobroker-Forum-Thread](https://forum.iobroker.net/topic/82263/), [ems-solarflow-api-control](https://github.com/basecubedev/ems-solarflow-api-control) (validiert gegen die SolarFlow 800 Pro 2), [homematic-forum.de Thread](https://homematic-forum.de/forum/viewtopic.php?t=87812).

---

## Bekannte Einschränkungen

- Die lokale API des Geräts scheint recht anspruchslos zu sein – Poll-Intervalle unter 5 s werden von der Community als instabil beschrieben (`interval` wird vom Modul auf mindestens 5 s begrenzt).
- mDNS-Erkennung des Geräts gilt als unzuverlässig; eine feste IP-Adresse ist die robuste Lösung, deshalb erwartet `define` diese direkt (wie bei den anderen lokalen Modulen in diesem Repository, z. B. [Plenticore](https://github.com/eckonator/FHEM-Plenticore) und [KSEM](https://github.com/eckonator/FHEM-KSEM)).
- "SolarFlow 800 Pro 2" wird in der offiziellen Zendure-Produktliste (Stand dieses READMEs) noch nicht namentlich aufgeführt, ist aber laut mehreren unabhängigen Community-Projekten kompatibel zur selben `zenSDK`-Local-API wie "SolarFlow800 Pro".
- Kein Webinterface/App (`www/`) enthalten – anders als die übrigen Module in diesem Repository, da der Fokus hier auf der Automatisierungslogik lag. Kann bei Bedarf nach demselben Muster (siehe [Plenticore](https://github.com/eckonator/FHEM-Plenticore/blob/master/www/plenticore/index.html)) ergänzt werden.

---

## Haftungsausschluss

Dieses Modul **schreibt aktiv in einen Batteriespeicher** – es verändert Lade- und Entladeleistung, Ziel- und Minimal-Ladezustand. Die genutzte lokale API ist unverschlüsselt, nicht authentifiziert und in Teilen nicht offiziell dokumentiert; einige Skalierungen und Verhaltensweisen wurden durch Messungen an einem einzelnen Gerät hergeleitet (siehe [Praxis-Hinweise](#praxis-hinweise-verifiziert-an-einer-solarflow-800-pro-2)).

Der Einsatz erfolgt auf eigene Gefahr. Vor dem Scharfschalten einer Automatik empfiehlt sich der [Trockenlauf](#2-trockenlauf-entscheiden-ohne-zu-schalten). Es besteht keine Verbindung zu Zendure oder Kostal; die Marken gehören den jeweiligen Herstellern.

## Lizenz

GPL v2 – siehe [LICENSE](LICENSE)

## Autor

Markus Eckert · [github.com/eckonator](https://github.com/eckonator)

## Verwandte Module / Links

- [73_Plenticore.pm](https://github.com/eckonator/FHEM-Plenticore) – FHEM-Modul für den Kostal Plenticore Wechselrichter (liefert `Battery_SoC` für die Automatisierung oben)
- [Zendure/zenSDK](https://github.com/Zendure/zenSDK) – offizielle lokale API-Dokumentation
- [Zendure/developer-device-data-report](https://github.com/Zendure/developer-device-data-report) – Vorläuferprojekt (MQTT-basiert)
- [ems-solarflow-api-control](https://github.com/basecubedev/ems-solarflow-api-control) – Referenzimplementierung mit expliziter Validierung auf der SolarFlow 800 Pro 2

#!/bin/bash
# Prüft den Build selbst: Ändert sich ein Projekt-Header, muss make jedes Objekt (und jedes direkt aus .cpp
# gebaute Testprogramm) neu übersetzen, das den Header einbindet – auch die moc-Objekte.
#
# Hintergrund (L34, 18.11.2026): moc_app.o hing nur an app.h. Nach einer Änderung an schnee.h/einstellungen.h
# blieb es veraltet, rechnete mit der alten Lage der App-Felder und gab für den D-Bus-Aufruf Fensterliste()
# einen QString aus fremdem Speicher zurück -> QtDBus wandelte ihn in UTF-8 -> qBadAlloc/std::bad_alloc (SIGABRT).
#
# Aufruf: tests/test_abhaengigkeiten.sh [B=build-ordner] [Ziele …]   (Standard: B=build, Ziele = all + Tests)
# Voraussetzung: der Build-Ordner ist aktuell (make -q); sonst bricht der Test mit Hinweis ab.
cd "$(dirname "$0")/.." || exit 1
MK=${MAKE:-make} # unter MSYS2 ruft das Makefile mit mingw32-make auf
B=build
if [[ "$1" == B=* ]]; then B=${1#B=}; shift; fi
ZIELE=("$@")
if [ ${#ZIELE[@]} -eq 0 ]; then
    ZIELE=(all $("$MK" -s --no-print-directory B="$B" zeige-testziele))
fi
if ! "$MK" -q B="$B" "${ZIELE[@]}" 2>/dev/null; then
    echo "FAIL: $B ist nicht aktuell – erst 'make B=$B ${ZIELE[*]}' ausführen"; exit 2
fi

tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
# 1) alle Übersetzungsbefehle (so wie make sie ausführen würde) und daraus die echten Header-Abhängigkeiten
"$MK" -n -B --no-print-directory B="$B" "${ZIELE[@]}" 2>/dev/null | grep -E '^[^ ]*(g\+\+|c\+\+|clang\+\+) .*\.cpp( |$)' | grep -E -- "-o $B/[^ ]+" > "$tmp/befehle"
n=0
while IFS= read -r befehl; do
    ziel=$(grep -oE -- "-o $B/[^ ]+" <<<"$befehl" | head -1 | cut -c4-)
    # -o ziel durch eine Abhängigkeitsdatei ersetzen, Objektdateien/Bibliotheken stören -MM nicht
    dep="$tmp/d$((n++))"
    # (-MMD/-MP des normalen Builds würden mit -MM eine zweite Abhängigkeitsdatei schreiben)
    mm=$(sed -E -e "s#-o $B/[^ ]+#-MM -MT x -o $dep#" -e 's# -MMD( |$)# #g; s# -MP( |$)# #g' <<<"$befehl")
    if ! eval "$mm" 2>/dev/null; then echo "FAIL: -MM für $ziel schlug fehl" >&2; touch "$tmp/mm-fehler"; continue; fi
    tr ' \\' '\n\n' < "$dep" | grep -E '\.h$' | while read -r h; do
        r=$(realpath -m --relative-to=. "$h")
        case "$r" in src/*|tests/*) echo "$ziel $r";; esac
    done
done < "$tmp/befehle" | sort -u > "$tmp/soll"
[ -e "$tmp/mm-fehler" ] && exit 1
[ -s "$tmp/soll" ] || { echo "FAIL: keine Übersetzungsbefehle gefunden"; exit 1; }

# 2) für jeden Projekt-Header: was würde make nach einer Änderung neu bauen?
fehler=0
for h in $(cut -d' ' -f2 "$tmp/soll" | sort -u); do
    "$MK" -n -W "$h" --no-print-directory B="$B" "${ZIELE[@]}" 2>/dev/null | grep -oE -- "-o $B/[^ ]+" | cut -c4- | sort -u > "$tmp/ist"
    while read -r ziel; do
        if ! grep -qxF "$ziel" "$tmp/ist"; then
            echo "FAIL: $ziel bindet $h ein, wird nach Änderung an $h aber nicht neu gebaut"; fehler=1
        fi
    done < <(awk -v h="$h" '$2 == h {print $1}' "$tmp/soll")
done
if [ $fehler -eq 0 ]; then
    echo "PASS: Header-Abhängigkeiten vollständig ($(wc -l < "$tmp/soll") Paare, $(cut -d' ' -f1 "$tmp/soll" | sort -u | wc -l) Ziele)"
fi
exit $fehler

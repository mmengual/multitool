#!/usr/bin/env bash
# Anti-veille, lot 2: does `pmset disablesleep 1` keep this Mac awake with the lid closed,
# through unplugging and plugging back in?
#
#   scripts/measure-lid.sh             # asks for the administrator password, 5 minutes at most
#   scripts/measure-lid.sh --dry-run 5 # no password, nothing changed, 5 seconds
#
# Writes a line per second: a missing stretch is a sleep. The setting is put back to 0 at
# the end, on ctrl-C and when the terminal closes. By hand: sudo pmset -a disablesleep 0
set -uo pipefail

DRY=0; DURATION=300
if [[ "${1:-}" == "--dry-run" ]]; then DRY=1; DURATION="${2:-5}"; fi
LOG="$HOME/Library/Logs/multitool-measure-lid.log"
SUDO_KEEPER=""

restore() {
    trap - EXIT INT TERM HUP
    [[ -n "$SUDO_KEEPER" ]] && kill "$SUDO_KEEPER" 2>/dev/null
    if [[ $DRY == 0 ]]; then
        sudo -n pmset -a disablesleep 0 || sudo pmset -a disablesleep 0
        # Not `pmset | grep -q`: grep leaves early, and pipefail turns the match into a failure.
        if [[ "$(pmset -g)" =~ SleepDisabled[[:space:]]+1 ]]; then
            echo "ATTENTION : la veille est encore coupée. Lancer : sudo pmset -a disablesleep 0"
        else
            echo "Veille normale rétablie."
        fi
    fi
}

if [[ $DRY == 0 ]]; then
    if [[ "$(pmset -g assertions)" == *"(Amphetamine)"* ]]; then
        echo "Amphetamine est active et fausserait l'essai. Termine sa session, puis relance."; exit 1
    fi
    sudo -v || exit 1
    trap restore EXIT
    trap 'exit 130' INT TERM HUP
    # The password stays valid until the end, to put the setting back without asking.
    ( while sleep 50; do sudo -n -v 2>/dev/null || exit; done ) & SUDO_KEEPER=$!
    sudo pmset -a disablesleep 1 || exit 1
fi

cat <<TXT
Essai de $DURATION s au plus. Dans l'ordre, Mac branché au départ, sans écran externe :
  1. fermer le capot, attendre 30 s
  2. débrancher le chargeur, attendre 30 s
  3. rebrancher le chargeur, attendre 30 s
  4. rouvrir le capot, puis ctrl-C dans cette fenêtre
TXT

: > "$LOG"
END=$(( $(date +%s) + DURATION ))
while (( $(date +%s) < END )); do
    lid=$(ioreg -r -k AppleClamshellState -d 1 | awk -F' = ' '/"AppleClamshellState"/ {print $2; exit}')
    power=$(pmset -g batt | sed -n "1s/.*'\(.*\)'.*/\1/p")
    locked=$(ioreg -n Root -d 1 | awk -F' = ' '/"IOConsoleLocked"/ {print $2; exit}')
    echo "$(date +%s)|$(date +%H:%M:%S)|lid=${lid:-?}|${power:-?}|locked=${locked:-?}" >> "$LOG"
    sleep 1
done &
LOOP=$!
report() {
    kill "$LOOP" 2>/dev/null; wait "$LOOP" 2>/dev/null
    echo; echo "Changements d'état :"
    awk -F'|' '{s=$3" "$4" "$5; if (s!=p) print "  "$2"  "s; p=s}' "$LOG"
    echo "Interruptions de plus de 5 s (veilles) :"
    awk -F'|' 'p && $1-p>5 {print "  "t" à "$2" : "$1-p" s"; n++} {p=$1; t=$2} END {if (!n) print "  aucune"; print NR" relevés"}' "$LOG"
    echo "Relevés : $LOG"
}
if [[ $DRY == 0 ]]; then trap 'report; restore' EXIT; else trap report EXIT; trap 'exit 130' INT TERM; fi
wait "$LOOP"

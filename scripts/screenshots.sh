#!/usr/bin/env bash
# Capturas de pantalla de la app en el simulador con datos de demostración (doc. 11 §9.3, RNF-EST-05).
# Uso: scripts/screenshots.sh <ruta/Recupera.app> [carpeta de salida]
#   SCREENS="today sleep today-claro"  solo esas pantallas («-claro», en el tema claro; «-grande», con letra muy grande); sin las del reloj
#   PAGES=8                            cada pantalla entera, bajando hasta 8 veces; `scripts/join_screenshots.py` las une en una imagen
set -euo pipefail
APP="$1"
OUT="${2:-screenshots}"
PAGES="${PAGES:-1}"
# La app avisa con un fichero cuando la pantalla está puesta (App/Services/ScreenshotSignal.swift). Lo máximo que se la espera.
MAX_WAIT="${MAX_WAIT:-120}"
mkdir -p "$OUT"

BUNDLE=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$APP/Info.plist")
UDID=$(xcrun simctl list devices available -j | python3 -c '
import json, sys
devices = json.load(sys.stdin)["devices"]
best = None
for runtime, items in devices.items():
    if "iOS" not in runtime:
        continue
    for d in items:
        name = d["name"]
        if not name.startswith("iPhone"):
            continue
        score = (runtime, name == "iPhone 17 Pro", "Pro" in name and "Max" not in name)
        if best is None or score > best[0]:
            best = (score, d["udid"], name, runtime)
print(best[1])
print(best[2] + " · " + best[3], file=sys.stderr)
')
echo "Simulador: $UDID"

xcrun simctl boot "$UDID" 2>/dev/null || true
xcrun simctl bootstatus "$UDID" -b
xcrun simctl ui "$UDID" appearance dark || true
xcrun simctl status_bar "$UDID" override --time "9:41" --batteryState charged --batteryLevel 100 --wifiBars 3 --cellularBars 4 || true
xcrun simctl install "$UDID" "$APP"
TMP="$(xcrun simctl get_app_container "$UDID" "$BUNDLE" data)/tmp"
READY="$TMP/captura-lista"
FINISHED="$TMP/captura-fin"

# La app pone las pantallas de la lista una tras otra y deja un fichero en cada página; quitarlo es la señal de seguir. Si se cierra o se
# queda parada, se vuelve a abrir desde la siguiente.
n=0
walk() {
  local list="$1" name page rest waited file
  while [ -n "$list" ]; do
    xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
    rm -f "$READY" "$FINISHED"
    xcrun simctl launch "$UDID" "$BUNDLE" -RecuperaScreenshots -RecuperaScreen "$list" -RecuperaPages "$PAGES" \
      -AppleLanguages "(es)" -AppleLocale es_ES >/dev/null
    while :; do
      waited=0
      until [ -f "$READY" ] || [ -f "$FINISHED" ] || [ "$waited" -ge $((MAX_WAIT * 5)) ]; do sleep 0.2; waited=$((waited + 1)); done
      if [ -f "$FINISHED" ]; then return 0; fi
      if [ ! -f "$READY" ]; then break; fi
      read -r name page rest < "$READY"
      while [ "${list%%,*}" != "$name" ] && [ "${list#*,}" != "$list" ]; do list="${list#*,}"; done
      if [ "$page" = 1 ]; then file="$(printf '%02d' $n)-$name"; n=$((n + 1)); echo "Captura: $file"; else file="$file-p$page"; fi
      xcrun simctl io "$UDID" screenshot "$OUT/$file.png" >/dev/null 2>&1
      echo "$file $rest" >> "$OUT/paginas.txt"
      file="${file%-p"$page"}"
      rm -f "$READY"
    done
    echo "Sin aviso de la app en «${list%%,*}»: se sigue con la siguiente"
    case "$list" in *,*) list="${list#*,}" ;; *) list="" ;; esac
  done
}

ALL_SCREENS="onboarding onboarding-2 onboarding-3 onboarding-4 onboarding-5 today waiting analysis recovery sleep alarm strain health vo2 journal journal-questions hub vitals day-activity trends report metric runs runs-training runs-goal runs-risk runs-performance runs-records runs-segments runs-workout runs-strategy runs-band runs-plan runs-library runs-all runs-zones goal-editor shoes run run-ai run-charts run-splits run-intervals run-segments run-form activity coach chat coach-settings profile my-data sources settings privacy calculate faces face-editor widgets panel panel-editor plan plan-editor start-workout finish-workout workout strength breathing today-claro hub-claro runs-claro today-grande"
LIST="${SCREENS:-$ALL_SCREENS}"
walk "${LIST// /,}"
xcrun simctl shutdown "$UDID" || true

# Esferas del Apple Watch (doc. 19): la app del reloj en su simulador, cada plantilla con datos de ejemplo a las 10:09:30.
WATCH_APP="$APP/Watch/RecuperaWatch.app"
[ -d "$WATCH_APP" ] || WATCH_APP="$(dirname "$APP")/../Debug-watchsimulator/RecuperaWatch.app"
if [ -d "$WATCH_APP" ] && [ -z "${SCREENS:-}" ]; then
  WUDID=$(xcrun simctl list devices available -j | python3 -c '
import json, sys
devices = json.load(sys.stdin)["devices"]
best = None
for runtime, items in devices.items():
    if "watchOS" not in runtime:
        continue
    for d in items:
        name = d["name"]
        score = (runtime, "Series" in name, "46mm" in name or "45mm" in name)
        if best is None or score > best[0]:
            best = (score, d["udid"], name, runtime)
print(best[1] if best else "")
if best: print(best[2] + " · " + best[3], file=sys.stderr)
')
  if [ -n "$WUDID" ]; then
    echo "Simulador del reloj: $WUDID"
    xcrun simctl boot "$WUDID" 2>/dev/null || true
    xcrun simctl bootstatus "$WUDID" -b
    xcrun simctl install "$WUDID" "$WATCH_APP"
    WBUNDLE=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$WATCH_APP/Info.plist")
    shoot_watch() {
      local name="$1"; shift
      xcrun simctl terminate "$WUDID" "$WBUNDLE" >/dev/null 2>&1 || true
      xcrun simctl launch "$WUDID" "$WBUNDLE" "$@" >/dev/null || { echo "No se pudo abrir la app del reloj ($name)"; return 0; }
      sleep "${WATCH_WAIT:-10}"
      xcrun simctl io "$WUDID" screenshot "$OUT/$name.png" >/dev/null 2>&1 || true
      echo "Captura: $name"
    }
    for face in ultraModular wayfinder recovery analog digital; do
      shoot_watch "watch-$face" -RecuperaScreenshots -RecuperaFace "$face"
    done
    shoot_watch "watch-ultraModular-noche" -RecuperaScreenshots -RecuperaFace ultraModular -RecuperaNight
    shoot_watch "watch-wayfinder-noche" -RecuperaScreenshots -RecuperaFace wayfinder -RecuperaNight
    xcrun simctl shutdown "$WUDID" || true
  else
    echo "No hay simulador de Apple Watch: sin capturas del reloj."
  fi
else
  echo "No está la app del reloj en $WATCH_APP: sin capturas del reloj."
fi
ls -la "$OUT"

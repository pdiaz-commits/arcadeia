#!/usr/bin/env bash
# Mide el agente de Metal Slug: N partidas sin ventana desde el savestate del
# inicio de la Mision 1 (sta/mslug/ms_m1.sta) y reporta la puntuacion final
# al perder las 3 vidas (sin continues).
# RAM: vidas 0x100377 (3 -> 0), score BCD 32 bits en 0x1081b6.
# Uso: ./scripts/eval_mslug.sh [partidas] [agente.lua]
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"
N="${1:-6}"
AGENT="${2:-$ROOT/scripts/mame/mslug_ai.lua}"
SECS="${MSLUG_SECS:-600}"
TMP="$(mktemp -d)"
export DYLD_FRAMEWORK_PATH="$ROOT/vendor/Frameworks"
export SDL_VIDEODRIVER=dummy SDL_AUDIODRIVER=dummy

for i in $(seq 1 "$N"); do
  cat > "$TMP/w$i.lua" <<LUA
_G.MSLUG_CONTINUE = false
_G.MSLUG_HUD = false
_G.MSLUG_DELAY = $(( (i - 1) * 13 ))
dofile("$AGENT")
local mem = manager.machine.devices[":maincpu"].spaces["program"]
local function sc() local v, s = mem:read_u32(0x1081b6), 0
  for k = 7, 0, -1 do s = s * 10 + ((v >> (k * 4)) & 0xf) end return s end
local n = 0
local function dump(done)
  local f = _G.io.open("$TMP/s$i.txt", "w"); f:write(sc(), " ", n, " ", done and 1 or 0, "\n"); f:close()
end
emu.register_frame_done(function() n = n + 1
  if n % 300 == 0 then dump(false) end
  if n > 60 and mem:read_u8(0x100377) == 0 then dump(true); manager.machine:exit() end
end)
LUA
  ./vendor/mame/mame0288-arm64/mame mslug -rompath roms -bios euro -state ms_m1 -state_directory sta \
    -autoboot_script "$TMP/w$i.lua" -video none -sound none -nothrottle \
    -keyboardprovider none -mouseprovider none -joystickprovider none \
    -seconds_to_run "$SECS" -skip_gameinfo >/dev/null 2>&1 &
done
wait

cat "$TMP"/s*.txt | awk '{s += $1; if ($1 > mx) mx = $1; n++; printf "  partida %d: score %d  (%d frames%s)\n", NR, $1, $2, $3 ? "" : ", sin terminar"}
  END {if (n > 0) printf "mslug: %d partidas - score medio %.0f - mejor %d\n", n, s / n, mx}'
rm -rf "$TMP"

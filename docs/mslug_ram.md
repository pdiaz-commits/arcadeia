# Metal Slug (mslug) — mapa de RAM y agente IA

Encontrado con sondas Lua el 2026-11-10 (MAME 0.288, `-bios euro`).

| Dirección | Qué es |
|---|---|
| `0x100377` (u8) | Vidas: 3 al empezar ("1UP=2"), baja 1 al **reaparecer**, 0 = game over / pantalla de continue |
| `0x1081b6` (u32) | Puntuación en BCD (8 dígitos) |
| `0x100300` + k·`0xA0` | Tabla de objetos (ranuras de 0xA0 bytes) |
| ranura +`0x00` (u32) | Rutina del objeto (`0xffffffff` = ranura libre) |
| ranura +`0x22` / +`0x24` (u16) | X / Y en el mundo (Y crece hacia **arriba**) |

Rutinas conocidas:

- `0x39532` — el jugador (su ranura cambia al reaparecer, buscarla por rutina).
- `0x613c4`, `0x61316` — bombas del helicóptero (primer "jefe" intermedio, misión 1).
- `0x77a96`, `0x30b28`, `0x77a8e`, `0x30bf6`, `0x31a9c`, `0x9c30a`, `0x9c410` — disparos del jugador e impactos.
- `0x52a`, `0x7810a` — explosiones.
- `0x55e7a` — granada en arco de soldado.
- `0x2de18` — tanque Metal Slug vacío esperando piloto (con `0x32010`, el cartel "IN", 40 px encima). Para subir: ir a su centro y saltar.
- `0x5f64c` — piedras del pantano (no es el tanque).

Ojo: la X/Y del jugador se actualiza cada 2 frames, y al morir el objeto del jugador
sigue existiendo ~150 frames (animación de muerte) antes de que baje el contador de
vidas. Para autopsias, mirar la ventana anterior a ese retraso.

Controles Neo Geo por Lua: puerto `:edge:joy:JOY1` (campos `P1 A` disparo, `P1 B`
salto, `P1 C` granada, direcciones), `:edge:joy:START`, `:AUDIO_COIN`.
Al pulsar start sale un tutorial "How to play" que se salta pulsando A.

## Herramientas

- `scripts/mame/mslug_ai.lua` — agente heurístico (modos: CORRE, DISPARA, ANTIAEREO,
  ESQUIVA, AVANCE-FORZADO). Ver con ventana: `.venv/bin/python scripts/play_mame.py --game metal_slug --render`
- `scripts/eval_mslug.sh [N] [agente.lua]` — N partidas sin ventana desde `sta/mslug/ms_m1.sta`.
- `scripts/train_mslug_params.py` — entrenador evolutivo de parámetros (`--apply` para aplicar).

## Progreso

| Versión | Score medio | Notas |
|---|---|---|
| ciego (derecha + disparo) | ~4.000 | muere 3 veces bajo el helicóptero |
| v1 | 2.900 | se atascaba disparando hacia arriba a los prisioneros |
| v1 + detector de atasco | 14.575 | |
| v2/v3 (patrulla antiaérea, paredes, granadas en arco) | ~18.000 | pasa el helicóptero, muere en el pantano |
| v4 (sube al tanque Metal Slug) | ~20.500 | 16 partidas, mejor 26.100 |
| v5 (v4 + entrenador: BOMB_DX 22, EVADE_FRAMES 24, AIR_DX 70, PUSH_FRAMES 120) | ~25.600 | 16 partidas, mejor 34.600 |

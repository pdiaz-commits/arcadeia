-- Metal Slug (mslug, Neo Geo) — agente heuristico v5 (v4 + parametros entrenados)
--
-- Mapa de RAM (sondas 2026-11-10, ver docs/mslug_ram.md):
--   0x100377  vidas (3 = "1UP=2"; baja 1 por muerte; 0 = game over/continue)
--   0x1081b6  puntuacion, 32 bits BCD
--   Tabla de objetos: ranuras de 0xA0 bytes desde 0x100300.
--     +0x00 (u32) rutina del objeto (0xffffffff = libre)
--     +0x22 (u16) X mundo   +0x24 (u16) Y mundo (crece hacia ARRIBA)
--   Jugador = objeto con rutina 0x39532 (su ranura cambia al reaparecer).
--   Bombas del helicoptero = rutinas 0x613c4 / 0x61316 (autopsia: las 3
--   muertes del agente ciego fueron bombas cayendo a dx<10 del jugador).
--
-- Controles Neo Geo: A = disparar, B = saltar, C = granada.

local ROOT = "/Users/pablo/Documents/arcade-ai"
local AGENT = "heuristic"

-- ── Parametros afinables (el entrenador los reescribe) ──────────────────
local BOMB_DX        = 22   -- |dx| bajo el que algo que cae encima es peligro
local BOMB_DY        = 150  -- altura maxima vigilada sobre el jugador
local EVADE_FRAMES   = 24   -- frames que dura una huida
local AIR_DY         = 50   -- objeto por encima de esto = blanco aereo
local AIR_DX         = 70  -- alcance horizontal para apuntar arriba
local HOLD_DX        = 120  -- enemigo de suelo delante: dejar de avanzar
local HOLD_MAX       = 90   -- frames max parado antes de avanzar igualmente
local GRENADE_DX     = 80   -- enemigo de suelo a esta distancia: granada
local GRENADE_CD     = 50   -- enfriamiento entre granadas
local AIR_GRENADE_CD = 70   -- granadas contra blancos aereos grandes
local SHOT_DX        = 70   -- proyectil rasante a esta distancia: saltar
local JUMP_CD        = 30
local FIRE_PERIOD    = 4    -- pulsar A 1 de cada N frames (autofire)
local STALL_FRAMES   = 240  -- sin subir la puntuacion tanto tiempo = atasco
local PUSH_FRAMES    = 120  -- frames de avance forzado al detectar atasco
local PUSH_JUMP_EVERY = 45  -- saltos durante el avance forzado
local ARC_DX         = 60   -- proyectil en arco acercandose: vigilar a esta distancia
local ARC_DY         = 110
local AIR_FOLLOW     = 70   -- antiaereo: si el blanco se aleja mas, seguirlo
local PATROL_FRAMES  = 36   -- antiaereo: cambiar de sentido cada N frames
local TANK_JUMP_DX   = 40   -- distancia al centro del tanque para saltar dentro
local WALL_FRAMES    = 4    -- empujando sin moverse N frames = pared

local CONTINUE = (_G.MSLUG_CONTINUE ~= false)  -- eval lo pone a false
local SHOW_HUD = (_G.MSLUG_HUD ~= false)
local START_DELAY = _G.MSLUG_DELAY or 0       -- frames quieto al empezar (varia la partida)

-- ── Hardware ────────────────────────────────────────────────────────────
local ports = manager.machine.ioport.ports
local J = ports[":edge:joy:JOY1"].fields
local S = ports[":edge:joy:START"].fields
local C = ports[":AUDIO_COIN"].fields
local mem = manager.machine.devices[":maincpu"].spaces["program"]
local scr = manager.machine.screens[":screen"]

local LIVES_ADDR = 0x100377
local SCORE_ADDR = 0x1081b6
local OBJ_FIRST, OBJ_LAST, OBJ_SIZE = 0x100300, 0x104000, 0xa0
local PLAYER_H = 0x39532
local TANK_H = 0x2de18   -- tanque SV-001 vacio esperando piloto (cartel IN)

-- Rutinas que NO son amenaza: partes del jugador, sus disparos e impactos,
-- explosiones y HUD (clasificadas por la sonda de movimiento).
local FRIENDLY = {}
for _, h in ipairs({
    0x39532, 0x38306, 0x77958, 0x778fc, 0x36a70, 0x35276, 0x37c40, 0x3916a,
    0x3795a, 0x32180,                                   -- jugador
    0x77a96, 0x30b28, 0x77a8e, 0x30bf6, 0x31a9c, 0x9c30a, 0x9c410, -- disparos
    0x52a, 0x7810a,                                     -- explosiones
    0x9b83e, 0x8c880,                                   -- HUD / camara
}) do FRIENDLY[h] = true end
local BOMB_H = { [0x613c4] = true, [0x61316] = true }

local function set(f, on) if on then f:set_value(1) else f:clear_value() end end
local function press(name, on) local f = J[name]; if f then set(f, on) end end

local function score()
    local v, s = mem:read_u32(SCORE_ADDR), 0
    for i = 7, 0, -1 do s = s * 10 + ((v >> (i * 4)) & 0xf) end
    return s
end

-- ── Estado ──────────────────────────────────────────────────────────────
local n = 0
local in_game = false
local last = {}              -- [addr] = {h, x, y} del frame anterior
local evade_until, evade_dir = 0, 0
local hold_frames = 0
local next_grenade, next_jump = 0, 0
local mode = "BOOT"
_G.MSLUG_MODE = function() return mode end
local threats_dbg = 0
local last_score, last_score_n, push_until = -1, 0, 0

local function scan()
    local P, objs = nil, {}
    for a = OBJ_FIRST, OBJ_LAST, OBJ_SIZE do
        local h = mem:read_u32(a)
        if h ~= 0xffffffff and h > 0 and h < 0x200000 then
            local x, y = mem:read_u16(a + 0x22), mem:read_u16(a + 0x24)
            if x ~= 0xffff and y ~= 0xffff then
                if h == PLAYER_H then P = { x = x, y = y }
                else objs[#objs + 1] = { a = a, h = h, x = x, y = y } end
            end
        end
    end
    return P, objs
end

local function release_all()
    for _, k in ipairs({ "P1 Left", "P1 Right", "P1 Up", "P1 Down", "P1 A", "P1 B", "P1 C" }) do press(k, false) end
end

-- Arranque desde el encendido: moneda, start, y A para saltar el tutorial.
local function boot(P)
    set(C["Coin 1"], n >= 900 and n < 1000 and (n % 20) < 6)
    set(S["1 Player Start"], n >= 1100 and n < 1400 and (n % 30) < 6)
    press("P1 A", n >= 1400 and (n % 10) < 3)
end

-- Tras game over: meter moneda y continuar (solo modo demo).
local function do_continue()
    local k = n % 120
    set(C["Coin 1"], k < 6)
    set(S["1 Player Start"], k >= 40 and k < 46)
end

-- Pared: si empujamos hacia un lado y la X no cambia, ese lado esta bloqueado
-- (borde de pantalla con la camara bloqueada en los jefes).
local push_dir, push_x, push_n, blocked_dir, blocked_until = 0, -1, 0, 0, 0
local patrol_dir, patrol_until = 1, 0
_G.MSLUG_DBG = function() return string.format("pd=%d bd=%d bu=%d pn=%d px=%d", patrol_dir, blocked_dir, blocked_until, push_n, push_x) end

local function track_wall(P, dir)
    if dir ~= 0 and dir == push_dir and P.x == push_x then
        push_n = push_n + 1
        if push_n >= WALL_FRAMES then blocked_dir, blocked_until = dir, n + 60 end
    else
        push_n = 0
    end
    push_dir, push_x = dir, P.x
end

local function free_dir(want)
    if want ~= 0 and want == blocked_dir and n < blocked_until then return -want end
    return want
end

local function think(P, objs)
    local now = n
    local bomb_l, bomb_r = 0, 0
    local air, ground_front, ground_near, shot_in = nil, nil, false, false
    local nthreat = 0

    local seen = {}
    for _, o in ipairs(objs) do
        local prev = last[o.a]
        local vx, vy = 0, 0
        local hx, hy = { o.x }, { o.y }   -- historial, de mas antiguo a mas reciente
        if prev and prev.h == o.h then
            -- velocidad sobre ~4 frames (muchos objetos se mueven a saltos)
            local k = #prev.hx
            vx, vy = (o.x - prev.hx[1]) / k, (o.y - prev.hy[1]) / k
            hx, hy = {}, {}
            for i = (k >= 4 and 2 or 1), k do hx[#hx + 1] = prev.hx[i]; hy[#hy + 1] = prev.hy[i] end
            hx[#hx + 1] = o.x; hy[#hy + 1] = o.y
        end
        seen[o.a] = { h = o.h, hx = hx, hy = hy }
        if not FRIENDLY[o.h] then
            local dx, dy = o.x - P.x, o.y - P.y
            if dx > 32767 then dx = dx - 65536 end
            if dy > 32767 then dy = dy - 65536 end
            -- descartar basura (fuera de pantalla) y piezas pegadas al jugador
            if math.abs(dx) < 330 and math.abs(dy) < 260 and not (math.abs(dx) <= 1 and math.abs(dy) <= 4) then
                nthreat = nthreat + 1
                local adx = math.abs(dx)
                -- 1) algo encima y cayendo (bombas)
                if dy > 6 and dy < BOMB_DY and adx < BOMB_DX and (BOMB_H[o.h] or vy < -0.5) then
                    if dx >= 0 then bomb_r = bomb_r + 1 else bomb_l = bomb_l + 1 end
                end
                -- 1b) proyectil en arco que se acerca por el aire (granadas)
                if dy > 6 and dy < ARC_DY and adx < ARC_DX and adx > 4 and dx * vx < 0 and math.abs(vx) >= 0.5 then
                    if dx >= 0 then bomb_r = bomb_r + 1 else bomb_l = bomb_l + 1 end
                end
                -- 2) blanco aereo
                if dy >= AIR_DY and adx < AIR_DX and not BOMB_H[o.h] then
                    if not air or adx < math.abs(air.dx) then air = { dx = dx, dy = dy } end
                end
                -- 3) suelo delante
                if dy < AIR_DY and dy > -40 then
                    if dx > 0 and dx < HOLD_DX then
                        if not ground_front or dx < ground_front then ground_front = dx end
                    end
                    if adx < GRENADE_DX then ground_near = true end
                    -- proyectil rasante acercandose rapido
                    if adx < SHOT_DX and adx > 8 and dx * vx < 0 and math.abs(vx) >= 2 and dy < 30 then
                        shot_in = true
                    end
                end
            end
        end
    end
    last = seen
    threats_dbg = nthreat

    local dir, up, jump, grenade = 0, false, false, false

    -- Huida: alejarse del lado donde cae la amenaza (o al reves si hay pared)
    if bomb_l + bomb_r > 0 and now >= evade_until then
        evade_dir = free_dir((bomb_r >= bomb_l) and -1 or 1)
        evade_until = now + EVADE_FRAMES
    end

    -- Detector de atasco: la puntuacion no se mueve -> avanzar a la fuerza
    local sc = score()
    if sc ~= last_score then last_score, last_score_n = sc, now end
    if now - last_score_n > STALL_FRAMES and now >= push_until then
        push_until = now + PUSH_FRAMES
        last_score_n = now
    end

    if now < evade_until then
        mode = "ESQUIVA"
        evade_dir = free_dir(evade_dir)
        dir = evade_dir
        if air then up = true end
    elseif now < push_until then
        mode = "AVANCE-FORZADO"
        dir = 1
        if air then up = true end
        if (push_until - now) % PUSH_JUMP_EVERY == 0 then next_jump = now + JUMP_CD end
    elseif air then
        -- Patrulla bajo el blanco: no parar nunca (las bombas caen donde estas)
        mode = "ANTIAEREO"
        up = true
        if air.dx > AIR_FOLLOW then patrol_dir = 1; patrol_until = now + PATROL_FRAMES
        -- (no perseguir hacia atras: suelen ser decorado/prisioneros y arrastran
        -- al jugador contra el borde izquierdo)
        elseif now >= patrol_until then patrol_dir = -patrol_dir; patrol_until = now + PATROL_FRAMES end
        patrol_dir = free_dir(patrol_dir)
        dir = patrol_dir
        if now >= next_grenade and math.abs(air.dx) < 60 then
            grenade = true; next_grenade = now + AIR_GRENADE_CD
        end
    elseif ground_front then
        hold_frames = hold_frames + 1
        if hold_frames < HOLD_MAX then
            mode = "DISPARA"
        else
            mode = "AVANZA-FUEGO"; dir = 1
            if hold_frames > HOLD_MAX * 2 then hold_frames = 0 end
        end
        if ground_near and now >= next_grenade then
            grenade = true; next_grenade = now + GRENADE_CD
        end
    else
        hold_frames = 0
        mode = "CORRE"
        dir = 1
    end

    -- Subir al tanque Metal Slug vacio (rutina 0x2de18): ir a su centro y saltar
    for _, o in ipairs(objs) do
        if o.h == TANK_H then
            local dx = o.x - P.x
            if dx > -60 and dx < 160 then
                mode = "SUBE-TANQUE"
                dir = (dx > 3) and 1 or ((dx < -3) and -1 or 0)
                if math.abs(dx) < TANK_JUMP_DX and now >= next_jump then next_jump = now + JUMP_CD end
            end
        end
    end
    track_wall(P, dir)
    -- obstaculo delante (caja, tanque, desnivel): saltar en vez de empujar
    if dir > 0 and blocked_dir == 1 and now < blocked_until and now >= next_jump then
        next_jump = now + JUMP_CD
    end

    if shot_in and now >= next_jump then
        jump = true; next_jump = now + JUMP_CD; mode = mode .. "+SALTO"
    end
    -- mantener B unos frames tras iniciar el salto
    if now < next_jump - JUMP_CD + 6 then jump = true end

    press("P1 Left", dir < 0)
    press("P1 Right", dir > 0)
    press("P1 Up", up)
    press("P1 Down", false)
    press("P1 B", jump)
    press("P1 C", grenade and (now % 2 == 0))
    press("P1 A", (now % FIRE_PERIOD) < (FIRE_PERIOD // 2))
end

emu.register_frame_done(function()
    n = n + 1
    local lives = mem:read_u8(LIVES_ADDR)
    local P, objs = scan()

    if not in_game then
        if P and lives > 0 then
            in_game = true
            set(C["Coin 1"], false); set(S["1 Player Start"], false)
        else
            boot(P); mode = "BOOT"
            return
        end
    end

    if n < START_DELAY then release_all(); mode = "ESPERA"; return end

    if lives == 0 then
        release_all()
        mode = "GAME OVER"
        if CONTINUE then do_continue() end
        return
    end
    set(C["Coin 1"], false); set(S["1 Player Start"], false)

    if not P then
        -- muerto / reapareciendo: seguir disparando hacia delante
        mode = "REAPARECE"
        press("P1 Right", true); press("P1 Left", false); press("P1 Up", false)
        press("P1 A", (n % FIRE_PERIOD) < (FIRE_PERIOD // 2))
        return
    end

    think(P, objs)
end)

if SHOW_HUD then
    emu.register_frame_done(function()
        pcall(function()
            scr:draw_text(4, 200, string.format("IA %s  vidas:%d  score:%d  amenazas:%d",
                mode, math.max(mem:read_u8(LIVES_ADDR) - 1, 0), score(), threats_dbg), 0xffffff00, 0x80000000)
        end)
    end)
end

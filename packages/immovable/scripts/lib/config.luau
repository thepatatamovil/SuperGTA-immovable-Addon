--!nocheck


local WHEEL_KEY = 0x5A      -- Z: tecla de la rueda
local WHEEL_PAD = {"LB", "DPAD_DOWN"}
local AIM_DEGREES = 4       -- grados de giro de cámara para llegar al borde de la rueda
local THROW_SPEED = 22      -- m/s al lanzar un coche
local EXPLODE_AT = 12       -- golpes que aguanta un coche antes de explotar
local CRUSH_EVERY = 0.7     -- segundos entre aplastamientos del mismo coche
local DENT_SPEED = 26       -- fuerza de la abolladura (m/s contra la prensa invisible)
local PUSH_SPEED = 1.8      -- velocidad a la que aparta un coche (m/s)
local MAX_CAR_SPEED = 3.5   -- un coche que él toca nunca sale más rápido que esto
local STIFFNESS = 0.05      -- rigidez de la chapa: MENOS = se hunde MÁS (1 = normal)
local KNOCK_FORCE = 14      -- empujon a farolas y objetos
local INCOMING = 3.0        -- m/s: un coche mas rapido que esto se estrella contra él
local PED_PUSH = 1.5        -- m/s con que cae la persona: MÁS = sale más lejos
local DOWN_GRACE = 0.7      -- segundos en el suelo antes de poder pisarla
local STOMP_EVERY = 0.35    -- segundos entre un corte y el siguiente
local STOMP_REACH = 0.38    -- metros entre el pie y la parte del cuerpo
local TORSO_SPLIT = true    -- pisar el torso lo parte en dos (false = las dos piernas)
-- Teclas que necesitan al personaje libre (saltar, entrar, pelear, apuntar)
local FREE_KEYS = {0x20, 0x46, 0x35, 0x01, 0x02, 0x04}

local VEHICLES, OBJECTS = 2, 16              -- banderas de los rayos
local WARMUP = 15           -- segundos sin tocar nada al arrancar la partida
local PRESS_MODEL = vise.mm3_64("prop_am_camera_action_01a")

return {WHEEL_KEY = WHEEL_KEY, WHEEL_PAD = WHEEL_PAD, AIM_DEGREES = AIM_DEGREES, THROW_SPEED = THROW_SPEED, EXPLODE_AT = EXPLODE_AT, CRUSH_EVERY = CRUSH_EVERY, DENT_SPEED = DENT_SPEED, PUSH_SPEED = PUSH_SPEED, MAX_CAR_SPEED = MAX_CAR_SPEED, STIFFNESS = STIFFNESS, KNOCK_FORCE = KNOCK_FORCE, INCOMING = INCOMING, PED_PUSH = PED_PUSH, DOWN_GRACE = DOWN_GRACE, STOMP_EVERY = STOMP_EVERY, STOMP_REACH = STOMP_REACH, TORSO_SPLIT = TORSO_SPLIT, FREE_KEYS = FREE_KEYS, VEHICLES = VEHICLES, OBJECTS = OBJECTS, WARMUP = WARMUP, PRESS_MODEL = PRESS_MODEL}

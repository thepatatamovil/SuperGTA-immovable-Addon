--!nocheck
-- Inamovible: nada mueve ni detiene al personaje.
-- Quieto es un muro. Andando, empuja y aplasta coches y tumba objetos.
-- Las personas se caen al chocar con él y se desmiembran al pisarlas.
-- Solo actúa con los poderes de SuperGTA activados (tecla P).
-- Mantén Z (mando: LB + cruceta abajo) para abrir la rueda; mueve el ratón
-- o el stick derecho y suelta para elegir.

-- Ajustes -----------------------------------------------------------------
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

local enabled, climb = true, false
local look_in = 0
local frozen, free_for, now, scan_in = nil, 0, 0, 0
local cars, things = {}, {}
local state = {}            -- por entidad: golpes dados, ultimo golpe
local sizes = {}            -- medidas por modelo
local press, ball, ball_asked, ball_at = nil, nil, -9, nil
local was_active, dents, models = false, 0, {}
local queue, press_free = {}, 0   -- abolladuras pendientes
local soft = {}             -- coches ya ablandados
local told_faces = {}       -- cara apuntada en el log por coche
local touched = {}          -- coches que él ha tocado hace poco
local shield = {}           -- coches que ahora mismo no pueden chocar con él
local contact_t = -9        -- última vez que tocó un coche
local roof_z = nil          -- altura suavizada al andar por encima
local seen = {}             -- coches vistos hace poco
local alive, told = 0, {}

-- Apunta en vise.log la primera vez que se hace cada cosa delicada:
-- si el juego se cierra, la última línea dice en qué estaba
local function step(text)
	if told[text] then return end
	told[text] = true
	vise.log("inamovible: paso: " .. text)
end

-- Si algo cerró el juego a medias, se queda apagado la vez siguiente
local probes = {}
local function may(kind)
	local key = "probe " .. kind
	if probes[kind] == nil then probes[kind] = vise.storage.get(key) or "new" end
	if probes[kind] == "trying" then
		step("apagado porque la otra vez el juego se cerró: " .. kind)
		return false
	end
	if probes[kind] ~= "ok" then
		probes[kind] = "ok"
		vise.storage.set(key, "trying")
		vise.timer.after(5000, function() vise.storage.set(key, "ok") end)
	end
	return true
end

-- Utilidades --------------------------------------------------------------
local function nat(name, sig, ...)
	local ok, a, b, c = pcall(vise.native.call, name, sig, ...)
	if ok then return a, b, c end
end

local function valid(h) return h ~= nil and vise.native.handle_valid(h) end
local function exists(h) return valid(h) and nat("ENTITY::DOES_ENTITY_EXIST", "h->b", h) == true end

local function coords(e)
	local x, y, z = nat("ENTITY::GET_ENTITY_COORDS", "h,b->v3", e, true)
	if x then return {x, y, z} end
end

local function velocity(e)
	local x, y, z = nat("ENTITY::GET_ENTITY_VELOCITY", "h,i32->v3", e, -1)
	return x or 0, y or 0, z or 0
end

local function set_velocity(e, x, y, z)
	nat("ENTITY::SET_ENTITY_VELOCITY", "h,v3->", e, x, y, z)
end

local function place(e, x, y, z)
	nat("ENTITY::SET_ENTITY_COORDS_NO_OFFSET", "h,v3,b,b,b,f32->", e, x, y, z, false, false, false, 0.0)
end

local function collision(e, on)
	nat("ENTITY::SET_ENTITY_COLLISION", "h,b,b,b->", e, on, on, false)
end

-- Sin choque entre los dos, solo durante este fotograma
local function ghost(a, b)
	nat("ENTITY::SET_ENTITY_NO_COLLISION_ENTITY", "h,h,b->", a, b, true)
	nat("ENTITY::SET_ENTITY_NO_COLLISION_ENTITY", "h,h,b->", b, a, true)
end

-- Lista de entidades cercanas que entrega el juego (peatones o vehículos)
local list_ptr = buffer.create(8)
local function game_list(name, sig, ...)
	if not (vise.memory and vise.memory.read) then return nil end
	buffer.fill(list_ptr, 0, 0)
	local a, b = ...
	if b ~= nil then nat(name, sig, a, list_ptr, b) else nat(name, sig, a, list_ptr) end
	local at = buffer.readu32(list_ptr, 0) + buffer.readu32(list_ptr, 4) * 4294967296
	if at == 0 then return nil end
	local head = vise.memory.read(at, 40)
	if not head or buffer.readu32(head, 16) ~= 16 then return nil end
	local n = math.min(buffer.readu32(head, 8), 64)
	local body = n > 0 and vise.memory.read(at + 40, n * 16)
	local list = {}
	if body then
		for i = 0, n - 1 do table.insert(list, buffer.readstring(body, i * 16, 16)) end
	end
	return list
end

local function joaat_i32(name)
	local k = vise.joaat(name)
	if k >= 2147483648 then k -= 4294967296 end
	return k
end
local flags_key, ver_key = joaat_i32("sm_flags"), joaat_i32("sm_ver")

local function decor(ped, key)
	return nat("DECORATOR::DECOR_GET_INT", "h,i32->i32", ped, key) or 0
end

-- SuperGTA publica su estado en el personaje: bit 1 = poderes, bit 2 = volando.
-- Sin SuperGTA instalado (sin sm_ver) el mod funciona siempre.
local function flying(ped) return (decor(ped, flags_key) // 2) % 2 == 1 end
local function powered(ped) return decor(ped, ver_key) == 0 or decor(ped, flags_key) % 2 == 1 end

local function freeze(ped)
	if frozen == ped then return end
	nat("ENTITY::FREEZE_ENTITY_POSITION", "h,b->", ped, true)
	frozen = ped
end

local function unfreeze()
	if valid(frozen) then nat("ENTITY::FREEZE_ENTITY_POSITION", "h,b->", frozen, false) end
	frozen = nil
end

local function moving()
	local i = vise.input
	if i.is_down(0x57) or i.is_down(0x41) or i.is_down(0x53) or i.is_down(0x44) then return true end
	return math.abs(i.pad_axis("LX")) + math.abs(i.pad_axis("LY")) > 0.2
end

-- Buscar lo que hay cerca (rayos, como en la versión 0.1) ------------------
local hit_b, at_b = buffer.create(16), buffer.create(16)
local normal_b, who_b = buffer.create(16), buffer.create(16)

local function probe(ped, a, b, flags)
	local id = nat("SHAPETEST::START_EXPENSIVE_SYNCHRONOUS_SHAPE_TEST_LOS_PROBE",
		"v3,v3,i32,h,i32->i32", a[1], a[2], a[3], b[1], b[2], b[3], flags, ped, 4)
	if not id or id == 0 then return nil end
	buffer.fill(hit_b, 0, 0)
	buffer.fill(who_b, 0, 0)
	local r = nat("SHAPETEST::GET_SHAPE_TEST_RESULT", "i32,buf,buf,buf,buf,b->i32",
		id, hit_b, at_b, normal_b, who_b, true)
	if r ~= 2 or buffer.readi32(hit_b, 0) == 0 then return nil end
	local e = buffer.readstring(who_b, 0, 16)
	if exists(e) then return e end
	return nil, true
end

local lo_buf, hi_buf = buffer.create(16), buffer.create(16)
local function size(e)
	local m = nat("ENTITY::GET_ENTITY_MODEL", "h->u64", e)
	if not m then return nil end
	if sizes[m] then return sizes[m] end
	buffer.fill(lo_buf, 0, 0)
	buffer.fill(hi_buf, 0, 0)
	nat("MISC::GET_MODEL_DIMENSIONS", "u64,buf,buf->", m, lo_buf, hi_buf)
	local s = {lo = {}, hi = {}}
	for i = 1, 3 do
		s.lo[i] = buffer.readf32(lo_buf, (i - 1) * 4)
		s.hi[i] = buffer.readf32(hi_buf, (i - 1) * 4)
		local d = s.hi[i] - s.lo[i]
		if not (d > 0 and d < 40) then return nil end
	end
	sizes[m] = s
	return s
end

-- Posicion de un punto del mundo vista desde la entidad
local function offset(e, p)
	local x, y, z = nat("ENTITY::GET_OFFSET_FROM_ENTITY_GIVEN_WORLD_COORDS", "h,v3->v3", e, p[1], p[2], p[3])
	if x then return {x, y, z} end
end

local function world(e, x, y, z)
	local a, b, c = nat("ENTITY::GET_OFFSET_FROM_ENTITY_IN_WORLD_COORDS", "h,v3->v3", e, x, y, z)
	if a then return {a, b, c} end
end

local function inside(o, s, margin)
	return o[1] > s.lo[1] - margin and o[1] < s.hi[1] + margin
		and o[2] > s.lo[2] - margin and o[2] < s.hi[2] + margin
		and o[3] > s.lo[3] - 1.0 and o[3] < s.hi[3] + 2.0
end

-- Prensa invisible: abolla de verdad la chapa -----------------------------
local function prepare_press(p)
	if ball and exists(ball) then return end
	ball = nil
	-- Primero mirar si ya ha aparecido el que se pidió
	if ball_at then
		for _, mission in ipairs({true, false}) do
			local e = nat("OBJECT::GET_CLOSEST_OBJECT_OF_TYPE", "v3,f32,u64,u64,b->h",
				ball_at[1], ball_at[2], ball_at[3], 6.0, PRESS_MODEL, 0, mission)
			if exists(e) then
				ball = e
				step("prensa lista")
				nat("ENTITY::SET_ENTITY_VISIBLE", "h,b->", e, false)
				collision(e, false)
				nat("ENTITY::FREEZE_ENTITY_POSITION", "h,b->", e, true)
				return
			end
		end
	end
	if now - ball_asked > 6 then
		ball_asked, ball_at = now, {p[1], p[2], p[3] + 40}
		step("crear la prensa invisible")
		nat("VISE::_CREATE_OBJECT", "u64,v3,b->i32", PRESS_MODEL, ball_at[1], ball_at[2], ball_at[3], true)
	end
end

-- dir: hacia donde va el golpe (de fuera hacia dentro del coche)
local function start_dent(car, ped, at, dir)
	if press or not (ball and exists(ball)) then return end
	local p = coords(car)
	local rx, ry, rz = nat("ENTITY::GET_ENTITY_ROTATION", "h,i32->v3", car, 2)
	if not (p and rx) then return end
	local vx, vy, vz = velocity(car)
	step("abollar un coche con la prensa")
	local bent = nat("VEHICLE::_GET_VEHICLE_PERMANENT_DEFORMATION", "h->f32", car)
	press = {bent = bent, car = car, pos = p, rot = {rx, ry, rz}, vel = {vx, vy, vz}, t = now, ped = ped, dir = dir}
	ghost(ball, ped)
	ghost(car, ped)
	shield[car], contact_t = now + 0.3, now
	place(ball, at[1] - dir[1] * 0.3, at[2] - dir[2] * 0.3, at[3] - dir[3] * 0.3)
	collision(ball, true)
	nat("PHYSICS::ACTIVATE_PHYSICS", "h->", car)
	-- el coche sale lanzado contra la prensa
	set_velocity(car, -dir[1] * DENT_SPEED, -dir[2] * DENT_SPEED, -dir[3] * DENT_SPEED)
end

local function end_dent()
	local d = press
	press = nil
	if ball and exists(ball) then
		collision(ball, false)
		place(ball, d.pos[1], d.pos[2], d.pos[3] + 40)
	end
	if not exists(d.car) then return end
	local q = coords(d.car)
	dents += 1
	if dents <= 30 then
		local n, car, before, rose = dents, d.car, d.bent, q and q[3] - d.pos[3] or 0
		vise.timer.after(600, function()
			if exists(car) then
				vise.log(string.format("inamovible: abolladura %d: subió %.2f m, deformación %s -> %s", n, rose,
					tostring(before), tostring(nat("VEHICLE::_GET_VEHICLE_PERMANENT_DEFORMATION", "h->f32", car))))
			end
		end)
	end
	place(d.car, d.pos[1], d.pos[2], d.pos[3] + 0.05)
	nat("ENTITY::SET_ENTITY_ROTATION", "h,v3,i32,b->", d.car, d.rot[1], d.rot[2], d.rot[3], 2, true)
	set_velocity(d.car, 0, 0, 0)   -- se queda donde estaba, sin salir lanzado
	nat("ENTITY::SET_ENTITY_ANGULAR_VELOCITY", "h,v3->", d.car, 0, 0, 0)
end

-- Aplastar un coche, cada vez un poco mas ---------------------------------
local function car_rule(name, car, on)
	nat("VEHICLE::" .. name, "h,b->", car, on)
end

-- on = true: ni fuego ni explosión por los golpes
local function calm(car, on)
	car_rule("SET_DISABLE_VEHICLE_ENGINE_FIRES", car, on)
	car_rule("SET_DISABLE_VEHICLE_PETROL_TANK_FIRES", car, on)
	car_rule("SET_VEHICLE_EXPLODES_ON_HIGH_EXPLOSION_DAMAGE", car, not on)
	car_rule("SET_DISABLE_EXPLODE_FROM_BODY_DAMAGE_ON_COLLISION", car, on)
	if on then car_rule("SET_ALLOW_VEHICLE_EXPLODES_ON_CONTACT", car, false) end
end

-- Motor y depósito se quedan donde toca, aunque el choque los dañe mas
local function hold(car, c)
	nat("VEHICLE::SET_VEHICLE_PETROL_TANK_HEALTH", "h,f32->", car, 1.0)
	nat("VEHICLE::SET_VEHICLE_ENGINE_HEALTH", "h,f32->", car, 1.0 - 0.8 * c.hits / EXPLODE_AT)
end

-- Dónde cae el golpe (cuentas sobre la caja del coche: x lados, y morro, z alto)

-- Por qué cara le toca: o = posición del personaje vista desde el coche
local function face_of(o, s)
	local ex = math.abs(o[1] - (s.hi[1] + s.lo[1]) / 2) - (s.hi[1] - s.lo[1]) / 2
	local ey = math.abs(o[2] - (s.hi[2] + s.lo[2]) / 2) - (s.hi[2] - s.lo[2]) / 2
	-- encima: dentro de la planta del coche y con los pies (1 m bajo el centro) en alto
	if ex <= 0 and ey <= 0 and o[3] - 1.0 > s.lo[3] + 0.45 then return "arriba" end
	if ey >= ex then return o[2] >= (s.hi[2] + s.lo[2]) / 2 and "morro" or "trasera" end
	return o[1] >= (s.hi[1] + s.lo[1]) / 2 and "derecha" or "izquierda"
end

-- Rayo (desde, hasta) para hallar la chapa, hacia dónde hunde y punto de reserva
local function dent_aim(face, o, s, n)
	local x = math.clamp(o[1], s.lo[1] * 0.75, s.hi[1] * 0.75)
	local y = math.clamp(o[2], s.lo[2] * 0.75, s.hi[2] * 0.75)
	local height, length = s.hi[3] - s.lo[3], s.hi[2] - s.lo[2]
	local mid, top = s.lo[3] + 0.42 * height, s.hi[3] + 0.6
	if face == "morro" or face == "trasera" then
		local way = face == "morro" and 1 or -1
		local tip = face == "morro" and s.hi[2] or s.lo[2]
		if n % 2 == 1 then      -- el frente: parachoques y faros
			return {x, tip + way * 0.6, mid}, {x, tip - way * 1.2, mid}, {0, -way, 0}, {x, tip * 0.95, mid}
		end
		local yy = tip - way * length * 0.13   -- encima: capó o maletero
		return {x, yy, top}, {x, yy, s.lo[3]}, {0, -way * 0.35, -1}, {x, yy, mid + 0.25}
	end
	if face == "arriba" then
		return {x, y, top}, {x, y, s.lo[3]}, {0, 0, -1}, {x, y, s.hi[3] * 0.8}
	end
	local way = face == "derecha" and 1 or -1
	local side = face == "derecha" and s.hi[1] or s.lo[1]
	local yy = math.clamp(y + (n % 2 == 0 and 0.45 or -0.15), s.lo[2] * 0.75, s.hi[2] * 0.75)
	local z = n % 2 == 0 and s.lo[3] + 0.6 * height or mid
	return {side + way * 0.6, yy, z}, {side - way * 1.0, yy, z}, {-way, 0, 0}, {side * 0.92, yy, z}
end

-- Piezas del coche: solo se rompen las que están donde golpea ---------------
-- hueso, tipo, número en el juego, sitio aproximado (-1..1, -1..1, 0..1), ajuste en y
local CAR_PARTS = {
	{"bumper_f", "bumper", nil, {0, 1, 0.25}, 0.55}, {"bumper_r", "bumper", nil, {0, -1, 0.25}, -0.65},
	{"headlight_l", "lamp", nil, {-0.7, 0.95, 0.45}}, {"headlight_r", "lamp", nil, {0.7, 0.95, 0.45}},
	{"taillight_l", "lamp", nil, {-0.7, -0.95, 0.5}}, {"taillight_r", "lamp", nil, {0.7, -0.95, 0.5}},
	{"bonnet", "lid", 4, {0, 0.65, 0.55}, 0.55}, {"boot", "lid", 5, {0, -0.8, 0.6}, -0.4},
	{"door_dside_f", "door", 0, {-1, 0.1, 0.45}, -0.5}, {"door_pside_f", "door", 1, {1, 0.1, 0.45}, -0.5},
	{"door_dside_r", "door", 2, {-1, -0.35, 0.45}, -0.5}, {"door_pside_r", "door", 3, {1, -0.35, 0.45}, -0.5},
	{"wheel_lf", "tyre", 0, {-0.95, 0.65, 0.15}}, {"wheel_rf", "tyre", 1, {0.95, 0.65, 0.15}},
	{"wheel_lr", "tyre", 4, {-0.95, -0.65, 0.15}}, {"wheel_rr", "tyre", 5, {0.95, -0.65, 0.15}},
	{"windscreen", "window", 6, {0, 0.3, 0.8}}, {"windscreen_r", "window", 7, {0, -0.55, 0.8}},
	{"window_lf", "window", 0, {-0.85, 0.05, 0.75}}, {"window_rf", "window", 1, {0.85, 0.05, 0.75}},
	{"window_lr", "window", 2, {-0.85, -0.35, 0.75}}, {"window_rr", "window", 3, {0.85, -0.35, 0.75}},
}
-- golpes en una pieza hasta que revienta
local BREAKS_AT = {lamp = 1, window = 2, tyre = 3, door = 4, lid = 4, bumper = 4}

local function spots_of(car, s)
	local list = {}
	for _, part in ipairs(CAR_PARTS) do
		local at
		local i = nat("ENTITY::GET_ENTITY_BONE_INDEX_BY_NAME", "h,i32->i32", car, joaat_i32(part[1]))
		if i and i > 0 then
			local x, y, z = nat("ENTITY::GET_WORLD_POSITION_OF_ENTITY_BONE", "h,i32->v3", car, i)
			if x and (x ~= 0 or y ~= 0) then
				at = offset(car, {x, y, z})
				if at then at[2] += part[5] or 0 end
			end
		end
		if not at then
			local f = part[4]
			at = {f[1] * s.hi[1], f[2] * s.hi[2], s.lo[3] + f[3] * (s.hi[3] - s.lo[3])}
		end
		table.insert(list, {name = part[1], kind = part[2], n = part[3], at = at, bone = i, hits = 0})
	end
	return list
end

local function break_part(car, q)
	if q.kind == "window" then
		nat("VEHICLE::SMASH_VEHICLE_WINDOW", "h,i32->", car, q.n)
	elseif q.kind == "tyre" then
		nat("VEHICLE::SET_VEHICLE_TYRE_BURST", "h,i32,b,f32->", car, q.n, false, 1000.0)
	elseif q.kind == "door" or q.kind == "lid" then
		nat("VEHICLE::SET_VEHICLE_DOOR_BROKEN", "h,i32,b->", car, q.n, false)
	end
end

local function damage_near(car, ped, c, s, point)
	c.spots = c.spots or spots_of(car, s)
	local order = {}
	for _, q in ipairs(c.spots) do
		local d = math.sqrt((q.at[1] - point[1]) ^ 2 + (q.at[2] - point[2]) ^ 2 + (q.at[3] - point[3]) ^ 2)
		if not q.broken then table.insert(order, {q = q, d = d}) end
	end
	table.sort(order, function(a, b) return a.d < b.d end)
	-- el daño se extiende un poco más con cada golpe
	local radius = 0.9 + 0.07 * c.hits
	for i = 1, math.min(#order, 4) do
		local q = order[i].q
		if i > 1 and order[i].d > radius then break end
		q.hits += 1
		nat("VEHICLE::_SET_VEHICLE_PART_DAMAGE", "h,u32,f32,b,b,h,i32->",
			car, vise.joaat(q.name), 0.35, true, true, ped, 0)
		if q.hits >= BREAKS_AT[q.kind] then
			q.broken = true
			break_part(car, q)
		end
	end
end

-- El punto de la chapa que corta el rayo (en coordenadas del coche)
local function surface(car, ped, from, to)
	local a, b = world(car, from[1], from[2], from[3]), world(car, to[1], to[2], to[3])
	if a and b and probe(ped, a, b, VEHICLES) == car then
		return offset(car, {buffer.readf32(at_b, 0), buffer.readf32(at_b, 4), buffer.readf32(at_b, 8)})
	end
end

local function queue_dent(car, ped, c, o)
	local s = size(car)
	if not (s and o) then return end
	local face = climb and "arriba" or face_of(o, s)
	local from, to, d, spare = dent_aim(face, o, s, c.hits)
	local point = surface(car, ped, from, to) or spare
	damage_near(car, ped, c, s, point)
	local l = math.sqrt(d[1] ^ 2 + d[2] ^ 2 + d[3] ^ 2)
	if #queue < 4 then
		table.insert(queue, {car = car, ped = ped, p = point, d = {d[1] / l, d[2] / l, d[3] / l}})
		if climb then
			-- segunda abolladura al lado, para que se hunda más ancho
			local x = math.clamp(point[1] + (c.hits % 2 == 0 and 0.5 or -0.5), s.lo[1] * 0.75, s.hi[1] * 0.75)
			table.insert(queue, {car = car, ped = ped, p = {x, point[2], point[3]}, d = {0, 0, -1}})
		end
	end
	if (told_faces[car] ~= face) then
		told_faces[car] = face
		vise.log("inamovible: golpe en un coche por: " .. face)
	end
end

local function next_dent()
	local q = table.remove(queue, 1)
	if not q or not exists(q.car) then return end
	local p, d = q.p, q.d
	local a = world(q.car, p[1], p[2], p[3])
	local b = world(q.car, p[1] + d[1], p[2] + d[2], p[3] + d[3])
	if a and b then start_dent(q.car, q.ped, a, {b[1] - a[1], b[2] - a[2], b[3] - a[3]}) end
end

local function crush(car, ped, o)
	local c = state[car] or {hits = 0, last = -9, car = true}
	state[car] = c
	if c.gone or now - c.last < CRUSH_EVERY then return end
	if nat("ENTITY::IS_ENTITY_DEAD", "h->b", car) == true then c.gone, c.last = true, now return end
	c.last, c.hits = now, c.hits + 1
	step("romper partes de un coche")

	if c.hits >= EXPLODE_AT then
		c.gone = true
		for i = #queue, 1, -1 do
			if queue[i].car == car then table.remove(queue, i) end
		end
		calm(car, false)
		step("explotar un coche")
		nat("VEHICLE::EXPLODE_VEHICLE", "h,b,b,h->", car, true, false, ped)
		return
	end

	calm(car, true)
	nat("VEHICLE::_SET_VEHICLE_DEFORMATION_SCALE", "h,f32->", car, STIFFNESS)
	if climb then
		-- El aplastado general de la 0.6: chapa, cristales y ruedas
		nat("VEHICLE::_SET_VEHICLE_PART_GROUP_DAMAGE", "h,u32,f32,b,b,h,i32->",
			car, vise.joaat("bodypanels"), 0.12, true, true, ped, 0)
		if c.hits == 2 then
			for _, w in ipairs({0, 1, 2, 3, 6, 7}) do
				nat("VEHICLE::SMASH_VEHICLE_WINDOW", "h,i32->", car, w)
			end
		elseif c.hits == 4 then
			for _, t in ipairs({0, 1, 4, 5}) do
				nat("VEHICLE::SET_VEHICLE_TYRE_BURST", "h,i32,b,f32->", car, t, false, 1000.0)
			end
		end
	end
	queue_dent(car, ped, c, o)
	hold(car, c)
end

-- Tumbar farolas y objetos ------------------------------------------------
local function knock(e, ped, fx, fy)
	local c = state[e]
	if c then return end
	state[e] = {hits = 1, last = now}
	step("tumbar un objeto")
	nat("ENTITY::FREEZE_ENTITY_POSITION", "h,b->", e, false)
	nat("PHYSICS::ACTIVATE_PHYSICS", "h->", e)
	nat("OBJECT::BREAK_ALL_OBJECT_FRAGMENT_BONES", "h->", e)
	nat("ENTITY::APPLY_FORCE_TO_ENTITY_CENTER_OF_MASS", "h,i32,v3,u64,b,b,b->",
		e, 1, fx * KNOCK_FORCE, fy * KNOCK_FORCE, 2.0, 0, false, true, false)
end

-- Coches alrededor y debajo
local DIRS = {{1, 0}, {0.7, 0.7}, {0, 1}, {-0.7, 0.7}, {-1, 0}, {-0.7, -0.7}, {0, -1}, {0.7, -0.7}}

local function scan(ped, p)
	step("buscar coches")
	local function note(e)
		if e and nat("ENTITY::IS_ENTITY_A_VEHICLE", "h->b", e) == true then seen[e] = now end
	end
	for _, z in ipairs({0, -0.6}) do
		for _, d in ipairs(DIRS) do
			note(probe(ped, {p[1], p[2], p[3] + z}, {p[1] + d[1] * 4.5, p[2] + d[2] * 4.5, p[3] + z}, VEHICLES))
		end
	end
	note(probe(ped, {p[1], p[2], p[3]}, {p[1], p[2], p[3] - 2.5}, VEHICLES))
	cars = {}
	for e in pairs(soft) do
		if not exists(e) then soft[e], told_faces[e] = nil, nil end
	end
	for e, t in pairs(seen) do
		if now - t < 2.0 and exists(e) then
			table.insert(cars, e)
			if not soft[e] then
				soft[e] = true
				nat("VEHICLE::_SET_VEHICLE_DEFORMATION_SCALE", "h,f32->", e, STIFFNESS)
				nat("VEHICLE::_ENABLE_VEHICLE_PART_BREAKING", "h,i32->", e, 1)
				nat("VEHICLE::SET_VEHICLE_WHEELS_CAN_BREAK", "h,b->", e, true)
				nat("VEHICLE::SET_VEHICLE_CAN_DEFORM_WHEELS", "h,b->", e, true)
			end
		else
			seen[e] = nil
		end
	end
	for e, c in pairs(state) do
		if now - c.last > 60 or not exists(e) then
			state[e] = nil
		elseif c.car and not c.gone and now - c.last < 4 then
			hold(e, c)
		end
	end
end

-- Objetos justo delante, a tres alturas y varios anchos
local function note_thing(e)
	local m = nat("ENTITY::GET_ENTITY_MODEL", "h->u64", e)
	if not m or models[m] or (models.n or 0) >= 30 then return end
	models[m], models.n = true, (models.n or 0) + 1
	vise.log(string.format("inamovible: delante: modelo %s, objeto=%s", tostring(m),
		tostring(nat("ENTITY::IS_ENTITY_AN_OBJECT", "h->b", e))))
end

local function look_ahead(ped, p, fx, fy)
	step("buscar objetos delante")
	things = {}
	local found = {}
	for _, z in ipairs({-0.7, -0.3, 0.2}) do
		for _, side in ipairs({0, 0.15, -0.15, 0.3, -0.3}) do
			local a = {p[1] - fy * side, p[2] + fx * side, p[3] + z}
			local e, solid = probe(ped, a, {a[1] + fx * 1.2, a[2] + fy * 1.2, a[3]}, OBJECTS)
			if solid then step("delante hay algo sólido sin entidad: eso no se puede tumbar") end
			if e and e ~= ball and not found[e] then
				found[e] = true
				note_thing(e)
				if nat("ENTITY::IS_ENTITY_AN_OBJECT", "h->b", e) == true
					and nat("ENTITY::IS_ENTITY_ATTACHED", "h->b", e) ~= true then
					table.insert(things, e)
				end
			end
		end
	end
end

-- Personas: se caen al chocar y se desmiembran al pisarlas ------------------
local Peds = {}
do
	local known = {}             -- personas cercanas
	local scan_in, next_cut, gun = 0, 0, nil
	local body_ptr = buffer.create(16)
	local ragdoll_req = buffer.create(256)
	buffer.writeu32(ragdoll_req, 0, 0x4349E22B)
	buffer.writei32(ragdoll_req, 4, 4000)     -- ms mínimos en el suelo
	buffer.writei32(ragdoll_req, 8, 20000)    -- ms máximos

	-- Protocolo del plugin de gore de SuperGTA (superman_gore.asi)
	local GORE_VERSION, ANSWERED, SPLIT, HIPS = 1, 0x1000000, 0x2000000, 0x4800
	local gore_key, cut_key = joaat_i32("sm_gore"), joaat_i32("sm_cut")
	local cutn_key, cutr_key = joaat_i32("sm_cutn"), joaat_i32("sm_cutr")

	local function set_decor(e, key, v)
		nat("DECORATOR::DECOR_SET_INT", "h,i32,i32->b", e, key, v)
		return decor(e, key) == v
	end

	-- Número que usa el juego para cada hueso, a partir de su nombre
	local function bone_tag(name)
		local h = 0
		local s = string.upper(name)
		for i = 1, #s do
			h = bit32.band(bit32.lshift(h, 4) + string.byte(s, i), 0xFFFFFFFF)
			local g = bit32.band(h, 0xF0000000)
			if g ~= 0 then h = bit32.bxor(h, bit32.rshift(g, 24)) end
			h = bit32.band(h, bit32.bnot(g))
		end
		return h % 0xFE8F + 0x170
	end

	local HEAD_TAG = 21030
	local L_FOOT, R_FOOT = bone_tag("SKEL_L_Foot"), bone_tag("SKEL_R_Foot")
	-- nombre, hueso, bit de corte, partes que ya la incluyen
	local PARTS = {
		{"cabeza", HEAD_TAG},
		{"torso", bone_tag("SKEL_Spine1")},
		{"mano izq", bone_tag("SKEL_L_Hand"), 0x8, {"antebrazo izq", "brazo izq"}},
		{"antebrazo izq", bone_tag("SKEL_L_Forearm"), 0x10, {"brazo izq"}},
		{"brazo izq", bone_tag("SKEL_L_UpperArm"), 0x20},
		{"mano der", bone_tag("SKEL_R_Hand"), 0x40, {"antebrazo der", "brazo der"}},
		{"antebrazo der", bone_tag("SKEL_R_Forearm"), 0x80, {"brazo der"}},
		{"brazo der", bone_tag("SKEL_R_UpperArm"), 0x100},
		{"pie izq", bone_tag("SKEL_L_Foot"), 0x200, {"pierna izq", "muslo izq", "torso"}},
		{"pierna izq", bone_tag("SKEL_L_Calf"), 0x400, {"muslo izq", "torso"}},
		{"muslo izq", bone_tag("SKEL_L_Thigh"), 0x800, {"torso"}},
		{"pie der", bone_tag("SKEL_R_Foot"), 0x1000, {"pierna der", "muslo der", "torso"}},
		{"pierna der", bone_tag("SKEL_R_Calf"), 0x2000, {"muslo der", "torso"}},
		{"muslo der", bone_tag("SKEL_R_Thigh"), 0x4000, {"torso"}},
	}

	local function bone(e, tag)
		local x, y, z = nat("PED::GET_PED_BONE_COORDS", "h,i32,v3->v3", e, tag, 0, 0, 0)
		if x and (x ~= 0 or y ~= 0) then return {x, y, z} end
	end

	local function note(e, ped)
		if e == ped or not exists(e) or nat("ENTITY::IS_ENTITY_A_PED", "h->b", e) ~= true then return end
		local k = known[e]
		if not k then
			k = {knocked = -9, gone = {}}
			known[e] = k
		end
		k.seen = now
	end

	-- La lista de peatones cercanos que da el juego
	local function nearby(ped)
		for _, e in ipairs(game_list("PED::GET_PED_NEARBY_PEDS", "h,buf,i32->", ped, 0) or {}) do
			note(e, ped)
		end
	end

	-- El más cercano a un punto, incluidos los que ya están muertos
	local function closest(ped, x, y, z)
		for _, dead in ipairs({false, true}) do
			buffer.fill(body_ptr, 0, 0)
			if nat("PED::GET_CLOSEST_PED", "v3,f32,b,b,buf,b,b,b,b->b",
				x, y, z, 1.5, true, true, body_ptr, false, true, dead, false) == true then
				note(buffer.readstring(body_ptr, 0, 16), ped)
			end
		end
	end

	local function knock(e, k, fx, fy)
		if now - k.knocked < 1.5 then return end
		k.knocked = now
		step("tirar a una persona")
		nat("PED::SET_PED_CAN_RAGDOLL", "h,b->", e, true)
		nat("PED::_REQUEST_RAGDOLL_FOR_PED", "h,buf->b", e, ragdoll_req)
		vise.timer.after(40, function()
			if exists(e) then set_velocity(e, fx * PED_PUSH, fy * PED_PUSH, 0.5) end
		end)
	end

	local function kill(e, ped)
		nat("ENTITY::SET_ENTITY_HEALTH", "h,i32,h,b,b->", e, 0, ped, false, false)
	end

	local function explode_head(e, ped)
		if not may("cabeza") then kill(e, ped) return end
		if not gun then
			for _, g in ipairs({0x33B3A657, 0x163B0DF6, 0x750A50D2, 0xB6579B91}) do
				if nat("WEAPON::IS_WEAPON_VALID", "u32->b", g) == true then gun = g break end
			end
		end
		step("reventar una cabeza")
		if gun then nat("PED::EXPLODE_PED_HEAD", "h,u32->", e, gun) end
		vise.timer.after(300, function() if exists(e) then kill(e, ped) end end)
	end

	local function sever(e, ped, part, k)
		local name, bits = part[1], part[3]
		k.gone[name] = true
		if name == "cabeza" then explode_head(e, ped) return end
		if nat("PED::IS_PED_HUMAN", "h->b", e) ~= true then kill(e, ped) return end
		if decor(ped, gore_key) ~= GORE_VERSION then
			step("sin el plugin de gore de SuperGTA no se pueden cortar brazos ni piernas")
			kill(e, ped)
			return
		end
		if name == "torso" then
			bits = (TORSO_SPLIT and may("torso")) and SPLIT or HIPS
		elseif not may("extremidad") then
			kill(e, ped)
			return
		end
		step("cortar " .. (name == "torso" and "el torso" or "una extremidad"))
		if not set_decor(e, cutr_key, 0) then kill(e, ped) return end
		local all = bits == SPLIT and bits or bit32.bor(decor(e, cut_key), bits)
		if not set_decor(e, cut_key, all) then kill(e, ped) return end
		if bits ~= SPLIT then kill(e, ped) end
		set_decor(ped, cutn_key, (decor(ped, cutn_key) + 1) % 1000000)
		-- Si el plugin no contesta, se podrá volver a intentar
		vise.timer.after(3000, function()
			if exists(e) and decor(e, cutr_key) < ANSWERED then
				k.gone[name] = nil
				vise.log("inamovible: el plugin de gore no ha contestado (" .. name .. ")")
			end
		end)
	end

	local function already(k, part)
		if k.gone[part[1]] then return true end
		for _, up in ipairs(part[4] or {}) do
			if k.gone[up] then return true end
		end
		return false
	end

	-- La parte del cuerpo que tiene debajo de un pie
	local function stomp(e, ped, k, feet)
		local best, best_d = nil, STOMP_REACH
		for _, part in ipairs(PARTS) do
			if not already(k, part) then
				local b = bone(e, part[2])
				for _, foot in ipairs(b and feet or {}) do
					local d = math.sqrt((foot[1] - b[1]) ^ 2 + (foot[2] - b[2]) ^ 2)
					if d < best_d and math.abs(foot[3] - b[3]) < 0.5 then best, best_d = part, d end
				end
			end
		end
		if best then
			next_cut = now + STOMP_EVERY
			sever(e, ped, best, k)
		end
	end

	function Peds.tick(ped, p, fx, fy, walking, dt)
		scan_in -= dt
		if scan_in <= 0 then
			scan_in = 0.15
			step("buscar personas")
			nearby(ped)
			closest(ped, p[1] + fx * 0.9, p[2] + fy * 0.9, p[3])
			closest(ped, p[1] + fx * 0.3, p[2] + fy * 0.3, p[3] - 0.9)
			for e, k in pairs(known) do
				if now - k.seen > 30 or not exists(e) then known[e] = nil end
			end
		end

		local feet
		for e, k in pairs(known) do
			local q = exists(e) and coords(e)
			if not q then continue end
			local dx, dy, dz = q[1] - p[1], q[2] - p[2], q[3] - p[3]
			local d = math.sqrt(dx * dx + dy * dy)
			if d > 2.0 or math.abs(dz) > 2.0 then continue end
			-- En un vehículo, o agarrado por alguien: no se toca
			if nat("PED::IS_PED_IN_ANY_VEHICLE", "h,b->b", e, true) == true
				or nat("ENTITY::IS_ENTITY_ATTACHED", "h->b", e) == true then continue end

			local limp = nat("PED::IS_PED_RAGDOLL", "h->b", e) == true
				or nat("PED::IS_PED_DEAD_OR_DYING", "h,b->b", e, true) == true
			-- Andando, nadie le frena; quieto, chocan contra él como contra un muro
			if walking or limp then ghost(ped, e) end

			local head = limp and bone(e, HEAD_TAG)
			local down = head and head[3] < p[3] - 0.35
			if not limp then
				local vx, vy = velocity(e)
				local rushes = -(vx * dx + vy * dy) / math.max(d, 0.01) > 2.0
				local bumps = walking and dx * fx + dy * fy > 0
				local above = dz < -0.5
				if d < 0.85 and (bumps or rushes or above) then knock(e, k, fx, fy) end
			elseif down and now - k.knocked > DOWN_GRACE and now >= next_cut and d < 1.4 then
				if not feet then
					feet = {}
					for _, tag in ipairs({L_FOOT, R_FOOT}) do
						local f = bone(ped, tag)
						if f then table.insert(feet, f) end
					end
				end
				stomp(e, ped, k, feet)
			end
		end
	end
end

-- Aplastar un coche entre las manos (prototipo) ----------------------------
-- Desde la rueda: coge el coche de delante y lo aprieta, o lo suelta.
local Aplastar = {}
do
	local SQUEEZES, BEAT = 6, 0.8 -- apretones y segundos que dura cada uno
	-- Grados que se suman a cada hueso: {brazos abiertos, brazos cerrados}
	-- Ajusta aquí: el 2.º número abre/cierra, el 3.º sube el brazo o dobla el codo
	local POSE = {
		skel_l_upperarm = {{0, 30, 62}, {0, -8, 62}},
		skel_r_upperarm = {{0, -30, 62}, {0, 8, 62}},
		skel_l_forearm = {{0, 0, 30}, {0, 0, 50}},
		skel_r_forearm = {{0, 0, 30}, {0, 0, 50}},
		skel_spine3 = {{0, 0, 0}, {0, 0, -6}},
	}
	local job, wanted = nil, false
	local DICT, CLIP = "inamovible_aplastar", "aplastar"

	-- true en cuanto el clip está sonando en el personaje
	local function play_clip(ped)
		if not vise.anim then return false end
		local ok, loaded = pcall(vise.anim.has_dict_loaded, DICT)
		if not (ok and loaded == true) then
			pcall(vise.anim.request_dict, DICT)
			return false
		end
		local done, r = pcall(vise.anim.play, ped, DICT, CLIP, {upper_body = true, secondary = true,
			loop = false, hold_last_frame = true, blend_in = 0.15, blend_out = 0.25, auto_request = true})
		local good = done and type(r) == "table" and r.status ~= "unavailable"
		vise.log("inamovible: animación de aplastar: " .. (good and tostring(r.status) or tostring(r)))
		return good
	end

	local function quat(x, y, z)
		local hx, hy, hz = math.rad(x) / 2, math.rad(y) / 2, math.rad(z) / 2
		local cx, sx, cy, sy, cz, sz = math.cos(hx), math.sin(hx), math.cos(hy), math.sin(hy), math.cos(hz), math.sin(hz)
		return {x = sx * cy * cz - cx * sy * sz, y = cx * sy * cz + sx * cy * sz,
			z = cx * cy * sz - sx * sy * cz, w = cx * cy * cz + sx * sy * sz}
	end

	local function pose(ped, k)
		if not (vise.anim and vise.anim.pose) then return end
		local set = {}
		for bone, r in pairs(POSE) do
			local a, b = r[1], r[2]
			set[bone] = {rot = quat(a[1] + (b[1] - a[1]) * k, a[2] + (b[2] - a[2]) * k, a[3] + (b[3] - a[3]) * k)}
		end
		local ok, sent = pcall(vise.anim.pose.set_many, ped, set, {additive = true, weight = 1, ttl = 200})
		if not (ok and sent) then step("el juego rechazó la pose de aplastar") end
	end

	local function attach()
		collision(job.car, false)
		nat("ENTITY::ATTACH_ENTITY_TO_ENTITY", "h,h,i32,v3,v3,b,b,b,b,i32->", job.car, job.ped, -1,
			0.0, job.y, job.z, 0.0, 0.0, 0.0, false, false, false, false, 2)
		job.held = true
	end

	local function detach()
		nat("ENTITY::DETACH_ENTITY", "h,b,b->", job.car, true, true)
		collision(job.car, true)
		job.held = false
	end

	function Aplastar.stop()
		if not job then return end
		for i = #queue, 1, -1 do
			if queue[i].car == job.car then table.remove(queue, i) end
		end
		if press and press.car == job.car then end_dent() end
		if job.clip and exists(job.ped) then pcall(vise.anim.stop, job.ped, DICT, CLIP, 0.25) end
		if exists(job.car) then
			detach()
			nat("PHYSICS::ACTIVATE_PHYSICS", "h->", job.car)
			shield[job.car] = now + 1.5
			-- que no explote solo por rozarlo después
			local c = state[job.car]
			if c then c.hits = math.min(c.hits, 2) end
		end
		job = nil
		unfreeze()
	end

	local function start(ped)
		local p = coords(ped)
		local fx, fy = nat("ENTITY::GET_ENTITY_FORWARD_VECTOR", "h->v3", ped)
		if not (p and fx) then return end
		local car = probe(ped, p, {p[1] + fx * 4, p[2] + fy * 4, p[3]}, VEHICLES)
		if not car or nat("ENTITY::IS_ENTITY_A_VEHICLE", "h->b", car) ~= true then
			vise.log("inamovible: aplastar: no hay ningún coche justo delante")
			return
		end
		if nat("ENTITY::IS_ENTITY_ATTACHED", "h->b", car) == true then
			vise.log("inamovible: aplastar: ese coche ya está enganchado a algo")
			return
		end
		local s = size(car)
		-- camiones y autobuses no caben entre las manos
		if not s or s.hi[1] - s.lo[1] > 3 or s.hi[2] - s.lo[2] > 7 then
			vise.log("inamovible: aplastar: ese vehículo es demasiado grande")
			return
		end
		nat("ENTITY::SET_ENTITY_AS_MISSION_ENTITY", "h,b,b->", car, true, true)
		calm(car, true)
		nat("VEHICLE::_SET_VEHICLE_DEFORMATION_SCALE", "h,f32->", car, STIFFNESS)
		-- la parte trasera queda delante de él, a la altura del pecho
		job = {car = car, ped = ped, s = s, t = 0, beat = 0, wait = 0,
			y = 0.35 - s.lo[2], z = 0.25 - (s.lo[3] + 0.42 * (s.hi[3] - s.lo[3]))}
		state[car] = state[car] or {hits = 0, last = now, car = true}
		step("coger un coche entre las manos")
		prepare_press(p)
		attach()
	end

	local function squeeze()
		local c, s = state[job.car], job.s
		if not c then return end
		c.hits, c.last = math.min(c.hits + 1, EXPLODE_AT - 1), now
		local y = s.lo[2] + 0.45
		local z = s.lo[3] + 0.42 * (s.hi[3] - s.lo[3])
		detach()
		for _, side in ipairs({1, -1}) do
			local x = (side == 1 and s.hi[1] or s.lo[1]) * 0.92
			damage_near(job.car, job.ped, c, s, {x, y, z})
			table.insert(queue, {car = job.car, ped = job.ped, p = {x, y, z}, d = {-side, 0, 0}})
		end
		hold(job.car, c)
	end

	function Aplastar.toggle() wanted = true end
	function Aplastar.busy() return job ~= nil end

	function Aplastar.throw(ped)
		if not job then return end
		local car = job.car
		local fx, fy = nat("ENTITY::GET_ENTITY_FORWARD_VECTOR", "h->v3", ped)
		Aplastar.stop()
		if fx and exists(car) then set_velocity(car, fx * THROW_SPEED, fy * THROW_SPEED, 6) end
	end

	-- true = está aplastando: el resto del mod no actúa en este fotograma
	function Aplastar.tick(ped, dt, allowed)
		local pressed = wanted
		wanted = false
		if job and (not allowed or job.ped ~= ped or not exists(job.car) or pressed) then
			Aplastar.stop()
			return false
		end
		if not job then
			if pressed and allowed then start(ped) end
			return job ~= nil
		end

		freeze(ped)
		prepare_press(coords(ped))
		-- el reloj empieza con la animación; si en 1 s no carga, se sigue sin ella
		if not job.clip and job.wait < 1 then
			job.clip = play_clip(ped)
			job.wait += dt
			if not job.clip then return true end
		end
		job.t += dt
		local beat = math.floor(job.t / BEAT)
		if beat >= SQUEEZES then
			Aplastar.stop()
			return false
		end
		-- cada apretón cierra un poco más que el anterior
		local u = job.t / BEAT - beat
		local from, to = beat / SQUEEZES * 0.6, (beat + 1) / SQUEEZES
		local e = u < 0.55 and (u / 0.55) ^ 3 or 1 - math.max(0, u - 0.75) / 0.25 * (1 - (0.6 * to - from) / (to - from))
		local tremble = (u > 0.55 and u < 0.75) and math.sin(job.t * 60) * 0.03 or 0
		-- sin el .zcd: la pose aproximada de antes
		if not job.clip then pose(ped, math.clamp(from + (to - from) * e + tremble, 0, 1)) end

		if u >= 0.55 and job.beat <= beat then
			job.beat = beat + 1
			squeeze()
		elseif not job.held and not press then
			local waiting = false
			for _, q in ipairs(queue) do
				if q.car == job.car then waiting = true end
			end
			if not waiting then attach() end
		end
		return true
	end
end

-- Rueda de acciones ---------------------------------------------------------
-- Para añadir una acción: una fila más en ITEMS (texto, disponible, hacer)
local Rueda = {}
do
	-- Todo lo que el juego no debe hacer con la rueda abierta.
	-- La mirada no está en la lista: con ella se apunta.
	local BLOCK = {0x4CF871D0, 0x0F39B3D4, 0x972F8D1E, 0xE8342FF2, 0x580C4473, 0xF1301666,
		0xAC4BD4F1, 0x8FFC75D6, 0xCEFD9220, 0x07CE1E61, 0xF84FA74F, 0xB2F377E8, 0xE30CD707,
		0xDE794E3E, 0xDB096B85, 0x06052D11, 0x7DCA9C75, 0xB73BCA77, 0xF19BE385, 0x9469BE68,
		0xCEE12B50, 0xD0842EDF, 0xF78D7337, 0x7F8D09B8, 0x9959A6F0, 0xF8982F00, 0xF63A17F9,
		0x26A18F47, 0x09A92B8B, 0xF6BB7378, 0x424BD2D2, 0xFEFAB9B4, 0x4D8FB4C1, 0xFDA83190,
		0xD9D0E1C0}
	for _, name in ipairs({"PHONE", "MAP", "OPEN_WHEEL_MENU", "CHARACTER_WHEEL", "NEXT_WEAPON",
		"PREV_WEAPON", "SELECT_NEXT_WEAPON", "SELECT_PREV_WEAPON", "TOGGLE_HOLSTER", "MELEE_ATTACK",
		"MELEE_ATTACK_LIGHT", "MELEE_ATTACK_HEAVY", "ATTACK", "ATTACK2", "AIM", "ENTER", "JUMP",
		"RELOAD", "COVER", "DUCK", "SPRINT", "CONTEXT", "SPECIAL_ABILITY", "MOVE_LR", "MOVE_UD",
		"LOOK_BEHIND", "NEXT_CAMERA"}) do
		table.insert(BLOCK, vise.joaat("INPUT_" .. name))
	end
	local open, picked, shut_at = false, nil, -9
	local cx, cy, last, in_degrees = 0, 0, nil, false
	local ctx = {}

	local function block()
		for _, h in ipairs(BLOCK) do nat("PAD::DISABLE_CONTROL_ACTION", "i32,u32,b->", 0, h, true) end
	end

	local ITEMS = {
		{text = function() return Aplastar.busy() and "Soltar coche" or "Aplastar coche" end,
			ready = function() return Aplastar.busy() or (ctx.free and ctx.near) end,
			run = function() Aplastar.toggle() end},
		{text = function() return "Lanzar coche" end,
			ready = function() return Aplastar.busy() end,
			run = function() Aplastar.throw(ctx.ped) end},
		{text = function() return "Explotar coche" end,
			ready = function() return ctx.free and ctx.target ~= nil and not Aplastar.busy() end,
			run = function()
				if not exists(ctx.target) then return end
				calm(ctx.target, false)
				nat("VEHICLE::EXPLODE_VEHICLE", "h,b,b,h->", ctx.target, true, false, ctx.ped)
			end},
		{text = function() return climb and "Atravesar coches" or "Subir a coches" end,
			ready = function() return enabled end,
			run = function() climb = not climb end},
		{text = function() return enabled and "Desactivar" or "Activar" end,
			ready = function() return true end,
			run = function() enabled = not enabled end},
	}

	local function held()
		local i = vise.input
		return i.is_down(WHEEL_KEY) or (i.pad_is_down(WHEEL_PAD[1]) and i.pad_is_down(WHEEL_PAD[2]))
	end

	local function car_ahead(ped, reach)
		local p = coords(ped)
		local fx, fy = nat("ENTITY::GET_ENTITY_FORWARD_VECTOR", "h->v3", ped)
		if not (p and fx) then return nil end
		local e = probe(ped, p, {p[1] + fx * reach, p[2] + fy * reach, p[3]}, VEHICLES)
		if e and nat("ENTITY::IS_ENTITY_A_VEHICLE", "h->b", e) == true then return e end
	end

	-- El ratón y el stick derecho giran la cámara: ese giro mueve el punto
	local function point()
		local pitch, _, yaw = nat("CAMERA::GET_GAMEPLAY_CAM_ROT", "i32->v3", 2)
		if pitch then
			if math.abs(yaw) > 3.2 or math.abs(pitch) > 1.6 then in_degrees = true end
			if last then
				local k = in_degrees and 1 or 180 / math.pi
				local full = in_degrees and 360 or 2 * math.pi
				local dy = (yaw - last[2] + full / 2) % full - full / 2
				cx -= dy * k / AIM_DEGREES
				cy -= (pitch - last[1]) * k / AIM_DEGREES
			end
			last = {pitch, yaw}
		end
		local l = math.sqrt(cx * cx + cy * cy)
		if l > 1 then cx, cy = cx / l, cy / l end
		if l < 0.35 then return nil end
		local turn = (math.atan2(cy, cx) + math.pi / 2) % (2 * math.pi)
		return math.floor(turn / (2 * math.pi / #ITEMS) + 0.5) % #ITEMS + 1
	end

	-- Foto de lo que se dibuja: el HUD no puede llamar al juego
	local view = nil

	function Rueda.tick(ped)
		local down = held()
		if down and not open then
			open, cx, cy, picked, last = true, 0, 0, nil, nil
			ctx = {ped = ped}
			ctx.free = enabled and powered(ped) and not flying(ped)
				and nat("PED::IS_PED_IN_ANY_VEHICLE", "h,b->b", ped, true) ~= true
			ctx.near = car_ahead(ped, 4)
			ctx.target = car_ahead(ped, 25)
		end
		-- se sigue bloqueando un momento después de cerrar
		if open or now - shut_at < 0.3 then block() end
		if not open then return end
		if down then
			picked = point()
			local list = {}
			for k, item in ipairs(ITEMS) do
				list[k] = {text = item.text(), ready = not not item.ready()}
			end
			view = {list = list, picked = picked, x = cx, y = cy}
		else
			open, view, shut_at = false, nil, now
			local item = picked and ITEMS[picked]
			if item and item.ready() then
				vise.log("inamovible: rueda: " .. item.text())
				item.run()
			end
		end
	end

	local function label(text, x, y, r, g, b, a)
		local w, h = vise.ui.measure_text(text)
		vise.ui.draw_text(x - w / 2, y - h / 2, text, r, g, b, a)
	end

	local function disc(x, y, radius, r, g, b, a)
		vise.ui.draw_rect(x - radius, y - radius, radius * 2, radius * 2, r, g, b, a, radius)
	end

	local function draw()
		local v = view
		if not v then return end
		local W, H = vise.ui.viewport_size()
		local x, y, R = W / 2, H / 2, H * 0.22
		local bw, bh = H * 0.2, H * 0.056
		disc(x, y, R * 1.55, 0.06, 0.06, 0.07, 0.55)       -- fondo
		disc(x, y, R * 0.46, 0.13, 0.13, 0.14, 0.95)       -- centro de hormigón
		for k, item in ipairs(v.list) do
			local a = -math.pi / 2 + (k - 1) * 2 * math.pi / #v.list
			local bx, by = x + math.cos(a) * R, y + math.sin(a) * R
			local on = v.picked == k
			local r, g, b = 0.16, 0.16, 0.17
			if on then
				if item.ready then r, g, b = 0.98, 0.76, 0.08 else r, g, b = 0.32, 0.32, 0.33 end
			end
			vise.ui.draw_rect(bx - bw / 2, by - bh / 2, bw, bh, r, g, b, 0.96, 6)
			local c = (on and item.ready) and 0.05 or (item.ready and 0.94 or 0.45)
			label(item.text, bx, by, c, c, c, 1)
		end
		disc(x + v.x * R * 0.36, y + v.y * R * 0.36, H * 0.007, 0.98, 0.76, 0.08, 1)
		local chosen = v.picked and v.list[v.picked]
		label(chosen and (chosen.ready and "Suelta" or "No disponible") or "Cancelar",
			x, y, 0.94, 0.94, 0.94, 1)
	end

	if vise.ui and vise.ui.on_hud then
		vise.ui.on_hud(draw)
	else
		vise.log("inamovible: este VISE no puede dibujar la rueda")
	end
end

-- Bucle principal ---------------------------------------------------------
vise.on_tick(function(dt)
	dt = dt or 0.016
	now += dt
	if press then
		if ball and exists(ball) then ghost(ball, press.ped) end
		if exists(press.car) then ghost(press.car, press.ped) end
		if now - press.t > 0.06 then
			end_dent()
			press_free = now + 0.05
		end
	elseif now >= press_free then
		next_dent()
	end

	for car, t in pairs(touched) do
		if now - t > 1.0 or not exists(car) then
			touched[car] = nil
		elseif not (press and press.car == car) and not (state[car] and state[car].gone) then
			local vx, vy, vz = velocity(car)
			local flat = math.sqrt(vx * vx + vy * vy)
			if flat > MAX_CAR_SPEED or vz > 1.0 then
				local k = math.min(1, MAX_CAR_SPEED / math.max(flat, 0.01))
				set_velocity(car, vx * k, vy * k, math.min(vz, 0))
				nat("ENTITY::SET_ENTITY_ANGULAR_VELOCITY", "h,v3->", car, 0, 0, 0)
			end
		end
	end

	local ped = nat("PLAYER::PLAYER_PED_ID", "->h")
	if not exists(ped) then alive = 0 return end
	-- Al cargar la partida no se toca nada durante unos segundos
	alive += dt
	if alive < WARMUP then return end
	step("empezar")
	if frozen and frozen ~= ped then unfreeze() end

	Rueda.tick(ped)

	local active = enabled and powered(ped)
	local can_crush = active and not flying(ped)
		and nat("PED::IS_PED_DEAD_OR_DYING", "h,b->b", ped, true) ~= true
		and nat("PED::IS_PED_IN_ANY_VEHICLE", "h,b->b", ped, true) ~= true
	if Aplastar.tick(ped, dt, can_crush) then return end
	if was_active and not active then
		nat("PED::SET_PED_CAN_RAGDOLL", "h,b->", ped, true)
		nat("PED::SET_PED_CAN_RAGDOLL_FROM_PLAYER_IMPACT", "h,b->", ped, true)
		for car, c in pairs(state) do
			if c.car and not c.gone and exists(car) then calm(car, false) end
		end
		table.clear(queue)
		vise.log("inamovible: en reposo")
	end
	was_active = active

	for _, key in ipairs(FREE_KEYS) do
		if vise.input.is_down(key) then free_for = 2.0 end
	end
	free_for = math.max(0, free_for - dt)

	if not active or flying(ped)
		or nat("PED::IS_PED_DEAD_OR_DYING", "h,b->b", ped, true) == true
		or nat("PED::IS_PED_IN_ANY_VEHICLE", "h,b->b", ped, true) == true
		or nat("PED::IS_PED_GETTING_INTO_A_VEHICLE", "h->b", ped) == true then
		unfreeze()
		return
	end

	nat("PED::SET_PED_CAN_RAGDOLL", "h,b->", ped, false)
	nat("PED::SET_PED_CAN_RAGDOLL_FROM_PLAYER_IMPACT", "h,b->", ped, false)

	local p = coords(ped)
	local fx, fy = nat("ENTITY::GET_ENTITY_FORWARD_VECTOR", "h->v3", ped)
	if not p or not fx then return end

	scan_in -= dt
	if scan_in <= 0 then
		scan_in = 0.1
		scan(ped, p)
		-- La prensa tarda en aparecer: se pide en cuanto hay un coche cerca
		if #cars > 0 then prepare_press(p) end
	end

	local walking = moving()
	Peds.tick(ped, p, fx, fy, walking, dt)
	local ahead = {p[1] + fx * 0.6, p[2] + fy * 0.6, p[3]}
	local touching, roof = false, nil

	for _, car in ipairs(cars) do
		local s = exists(car) and size(car)
		local o = s and offset(car, p)
		local q = s and coords(car)
		if o and q then
			local over = inside(o, s, 0.2)
			local front = offset(car, ahead)
			local contact = over or (front and inside(front, s, 0.3))
			local dx, dy = p[1] - q[1], p[2] - q[2]
			local d = math.max(math.sqrt(dx * dx + dy * dy), 0.01)
			local vx, vy, vz = velocity(car)
			local closing = (vx * dx + vy * dy) / d
			local close = math.max(math.abs(o[1]) - s.hi[1], math.abs(o[2]) - s.hi[2]) < 1.5

			if close and closing > INCOMING and not press then
				-- Le embisten: el coche se para en seco y se abolla
				set_velocity(car, 0, 0, vz)
				crush(car, ped, o)
			elseif over or (walking and close) then
				-- Solo atraviesa en modo de subirse a coches, o si ya está metido dentro del coche
				local within = o[1] > s.lo[1] and o[1] < s.hi[1] and o[2] > s.lo[2] and o[2] < s.hi[2]
				if climb or within then ghost(ped, car) end
				if contact then
					touching = true
					touched[car] = now
					-- Empujar: el coche se aparta algo mas rapido de lo que él anda
					if walking and not climb and not (press and press.car == car) then
						local px, py = velocity(ped)
						local push = math.clamp(math.sqrt(px * px + py * py) + 0.3, PUSH_SPEED, MAX_CAR_SPEED)
						nat("PHYSICS::ACTIVATE_PHYSICS", "h->", car)
						set_velocity(car, fx * push, fy * push, vz)
					end
					if walking then crush(car, ped, o) end
					if over and climb then
						-- Altura a la que pisa: cada golpe hunde el techo un poco mas
						local hits = state[car] and state[car].hits or 0
						local top = world(car, o[1], o[2], s.hi[3] - math.min(hits * 0.12, 0.6))
						if top then roof = math.max(roof or top[3], top[3]) end
					end
				end
			end
		end
	end

	look_in -= dt
	if walking then
		if look_in <= 0 then
			look_in = 0.05
			look_ahead(ped, p, fx, fy)
		end
		for _, e in ipairs(things) do
			if exists(e) then
				ghost(ped, e)
				knock(e, ped, fx, fy)
			end
		end
	else
		things = {}
	end

	if touching then contact_t = now end
	for car, till in pairs(shield) do
		if now > till or not exists(car) then shield[car] = nil else ghost(ped, car) end
	end
	-- Si algo le empuja hacia atrás, hacia arriba o muy rápido, se anula
	if now - contact_t < 0.6 and free_for <= 0 then
		local vx, vy, vz = velocity(ped)
		if vx * fx + vy * fy < -0.8 or vx * vx + vy * vy > 81 or vz > 3.5 then
			local v = walking and 1.5 or 0
			set_velocity(ped, fx * v, fy * v, math.min(vz, 0))
			step("frenado un empujón contra el personaje")
		end
	end

	-- Subir por encima del coche en vez de atravesarlo
	-- Mientras la prensa mueve el coche, se mantiene la altura anterior
	if not (climb and roof) then
		roof_z = nil
	elseif not roof_z then
		roof_z = roof
	elseif not press then
		roof_z += (roof - roof_z) * math.min(1, dt * 6)
	end
	if climb and roof then
		for car in pairs(touched) do
			if not (press and press.car == car) then
				nat("ENTITY::SET_ENTITY_ANGULAR_VELOCITY", "h,v3->", car, 0, 0, 0)
			end
		end
		unfreeze()
		local _, _, vz = velocity(ped)
		local gap = roof_z + 1.0 - p[3]
		local up = math.abs(gap) < 0.05 and 0 or math.clamp(gap * 5, -1.5, 3)
		if walking then
			set_velocity(ped, fx * 1.6, fy * 1.6, up)
		else
			set_velocity(ped, 0, 0, math.max(up, math.min(vz, 0)))
		end
		return
	end

	-- Quieto: congelado, todo choca contra él como contra un muro
	if not walking and not touching and free_for <= 0
		and nat("ENTITY::IS_ENTITY_IN_AIR", "h->b", ped) ~= true then
		freeze(ped)
	else
		unfreeze()
	end
end)

vise.on_unload(function()
	Aplastar.stop()
	unfreeze()
	if press then end_dent() end
	if ball and exists(ball) then nat("OBJECT::DELETE_OBJECT", "buf->", buffer.fromstring(ball)) end
	local ped = nat("PLAYER::PLAYER_PED_ID", "->h")
	if valid(ped) then
		nat("PED::SET_PED_CAN_RAGDOLL", "h,b->", ped, true)
		nat("PED::SET_PED_CAN_RAGDOLL_FROM_PLAYER_IMPACT", "h,b->", ped, true)
	end
end)

--!nocheck
local S = require("@/state")
local C = require("@/config")
local CRUSH_EVERY = C.CRUSH_EVERY
local EXPLODE_AT = C.EXPLODE_AT
local STIFFNESS = C.STIFFNESS
local VEHICLES = C.VEHICLES
local U = require("@/util")
local exists = U.exists
local joaat_i32 = U.joaat_i32
local nat = U.nat
local step = U.step
local Pr = require("@/probe")
local at_b = Pr.at_b
local offset = Pr.offset
local probe = Pr.probe
local size = Pr.size
local world = Pr.world
local Pe = require("@/press")
local start_dent = Pe.start_dent
local queue = S.queue
local state = S.state
local told_faces = S.told_faces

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
	local face = S.climb and "arriba" or face_of(o, s)
	local from, to, d, spare = dent_aim(face, o, s, c.hits)
	local point = surface(car, ped, from, to) or spare
	damage_near(car, ped, c, s, point)
	local l = math.sqrt(d[1] ^ 2 + d[2] ^ 2 + d[3] ^ 2)
	if #queue < 4 then
		table.insert(queue, {car = car, ped = ped, p = point, d = {d[1] / l, d[2] / l, d[3] / l}})
		if S.climb then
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
	if c.gone or S.now - c.last < CRUSH_EVERY then return end
	if nat("ENTITY::IS_ENTITY_DEAD", "h->b", car) == true then c.gone, c.last = true, S.now return end
	c.last, c.hits = S.now, c.hits + 1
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
	if S.climb then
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

return {calm = calm, hold = hold, damage_near = damage_near, next_dent = next_dent, crush = crush}

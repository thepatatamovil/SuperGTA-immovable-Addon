--!nocheck
local S = require("@/state")
local C = require("@/config")
local EXPLODE_AT = C.EXPLODE_AT
local STIFFNESS = C.STIFFNESS
local THROW_SPEED = C.THROW_SPEED
local VEHICLES = C.VEHICLES
local U = require("@/util")
local collision = U.collision
local coords = U.coords
local exists = U.exists
local freeze = U.freeze
local nat = U.nat
local set_velocity = U.set_velocity
local step = U.step
local unfreeze = U.unfreeze
local Pr = require("@/probe")
local probe = Pr.probe
local size = Pr.size
local Pe = require("@/press")
local end_dent = Pe.end_dent
local prepare_press = Pe.prepare_press
local V = require("@/vehicles")
local calm = V.calm
local damage_near = V.damage_near
local hold = V.hold
local queue = S.queue
local shield = S.shield
local state = S.state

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
		if S.press and S.press.car == job.car then end_dent() end
		if job.clip and exists(job.ped) then pcall(vise.anim.stop, job.ped, DICT, CLIP, 0.25) end
		if exists(job.car) then
			detach()
			nat("PHYSICS::ACTIVATE_PHYSICS", "h->", job.car)
			shield[job.car] = S.now + 1.5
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
		state[car] = state[car] or {hits = 0, last = S.now, car = true}
		step("coger un coche entre las manos")
		prepare_press(p)
		attach()
	end

	local function squeeze()
		local c, s = state[job.car], job.s
		if not c then return end
		c.hits, c.last = math.min(c.hits + 1, EXPLODE_AT - 1), S.now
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
		elseif not job.held and not S.press then
			local waiting = false
			for _, q in ipairs(queue) do
				if q.car == job.car then waiting = true end
			end
			if not waiting then attach() end
		end
		return true
	end
end

return {Aplastar = Aplastar}

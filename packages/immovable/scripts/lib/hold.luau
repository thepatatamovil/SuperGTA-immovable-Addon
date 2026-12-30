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
	-- Pose local basada en el eje anatómico verificado por VISE:
	-- el brazo nace hacia +X, Y negativo lo eleva hacia delante y el codo
	-- flexiona alrededor de -Z. No se usa el clip .zcd antiguo: su espejo
	-- de cuaterniones hacía girar la cadena del brazo y podía voltear el ped.
	local function quat_axis(x, y, z, degrees)
		local h = math.rad(degrees) * 0.5
		local s = math.sin(h)
		return {x = x * s, y = y * s, z = z * s, w = math.cos(h)}
	end

	local function qmul(a, b)
		return {
			x = a.w * b.x + a.x * b.w + a.y * b.z - a.z * b.y,
			y = a.w * b.y - a.x * b.z + a.y * b.w + a.z * b.x,
			z = a.w * b.z + a.x * b.y - a.y * b.x + a.z * b.w,
			w = a.w * b.w - a.x * b.x - a.y * b.y - a.z * b.z,
		}
	end

	-- Reflexión correcta de un cuaternión al pasar del brazo derecho al
	-- izquierdo (plano sagital): (x, -y, -z, w).
	local function mirror(q)
		return {x = q.x, y = -q.y, z = -q.z, w = q.w}
	end

	local function smooth(k)
		k = math.clamp(k, 0, 1)
		return k * k * (3 - 2 * k)
	end

	local function pose(ped, k)
		if not (vise.anim and vise.anim.pose and vise.anim.pose.set_many) then return end
		-- Hombros adelantados y elevados; el codo se flexiona durante el
		-- esfuerzo. La muñeca conserva una orientación natural, sin torsión.
		local upper_r = qmul(quat_axis(0, 1, 0, -72), quat_axis(0, 0, 1, 34 - 26 * k))
		local fore_r = qmul(quat_axis(1, 0, 0, 7), quat_axis(0, 0, 1, -40 - 25 * k))
		local hand_r = quat_axis(1, 0, 0, -90)
		local upper_l, fore_l, hand_l = mirror(upper_r), mirror(fore_r), mirror(hand_r)
		local set = {
			skel_r_upperarm = {rot = upper_r},
			skel_r_forearm = {rot = fore_r},
			skel_r_hand = {rot = hand_r},
			skel_l_upperarm = {rot = upper_l},
			skel_l_forearm = {rot = fore_l},
			skel_l_hand = {rot = hand_l},
		}
		local ok, sent = pcall(vise.anim.pose.set_many, ped, set, {additive = true, weight = 1, ttl = 200})
		if not (ok and sent) then step("el juego rechazó la pose de aplastar") end
	end
	local job, wanted = nil, false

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
		job = {car = car, ped = ped, s = s, t = 0, beat = 0,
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
		job.t += dt
		local beat = math.floor(job.t / BEAT)
		if beat >= SQUEEZES then
			Aplastar.stop()
			return false
		end
		-- cada apretón cierra un poco más que el anterior
		local u = job.t / BEAT - beat
		local from, to = beat / SQUEEZES * 0.6, (beat + 1) / SQUEEZES
		-- 12% de anticipación, cierre progresivo, compresión y retroceso.
		local close
		if u < 0.12 then
			close = 0
		elseif u < 0.58 then
			close = smooth((u - 0.12) / 0.46)
		elseif u < 0.76 then
			close = 1
		else
			close = 1 - smooth((u - 0.76) / 0.24)
		end
		local tremble = (u > 0.58 and u < 0.76) and math.sin(job.t * 58) * 0.018 or 0
		-- La amplitud base crece entre apretones, pero cada uno recupera
		-- parcialmente la postura antes de iniciar el siguiente.
		local amount = math.clamp(from + (to - from) * close + tremble, 0, 1)
		pose(ped, amount)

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

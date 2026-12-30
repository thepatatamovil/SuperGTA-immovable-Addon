--!nocheck
-- Inamovible: nada mueve ni detiene al personaje.
-- Quieto es un muro. Andando, empuja y aplasta coches y tumba objetos.
-- Las personas se caen al chocar con él y se desmiembran al pisarlas.
-- Solo actúa con los poderes de SuperGTA activados (tecla P).
-- Mantén Z (mando: LB + cruceta abajo) para abrir la rueda; mueve el ratón
-- o el stick derecho y suelta para elegir.

local S = require("@/state")
local C = require("@/config")
local FREE_KEYS = C.FREE_KEYS
local INCOMING = C.INCOMING
local MAX_CAR_SPEED = C.MAX_CAR_SPEED
local PUSH_SPEED = C.PUSH_SPEED
local WARMUP = C.WARMUP
local U = require("@/util")
local coords = U.coords
local exists = U.exists
local flying = U.flying
local freeze = U.freeze
local ghost = U.ghost
local moving = U.moving
local nat = U.nat
local powered = U.powered
local set_velocity = U.set_velocity
local step = U.step
local unfreeze = U.unfreeze
local valid = U.valid
local velocity = U.velocity
local Pr = require("@/probe")
local inside = Pr.inside
local offset = Pr.offset
local size = Pr.size
local world = Pr.world
local Pe = require("@/press")
local end_dent = Pe.end_dent
local prepare_press = Pe.prepare_press
local V = require("@/vehicles")
local calm = V.calm
local crush = V.crush
local next_dent = V.next_dent
local W = require("@/world")
local knock = W.knock
local look_ahead = W.look_ahead
local scan = W.scan
local Pd = require("@/peds")
local Peds = Pd.Peds
local H = require("@/hold")
local Aplastar = H.Aplastar
local queue = S.queue
local shield = S.shield
local state = S.state
local touched = S.touched
local Wh = require("@/wheel")

-- Si la rueda falla, los vehículos siguen funcionando
local wheel_failed = false
local function run_wheel(ped)
	local ok, err = pcall(Wh.tick, ped)
	if not ok then
		S.wheel_open = false
		if not wheel_failed then
			wheel_failed = true
			vise.log("inamovible: la rueda ha fallado: " .. tostring(err))
		end
	end
end

-- Bucle principal ---------------------------------------------------------
vise.on_tick(function(dt)
	dt = dt or 0.016
	S.now += dt
	if S.press then
		if S.ball and exists(S.ball) then ghost(S.ball, S.press.ped) end
		if exists(S.press.car) then ghost(S.press.car, S.press.ped) end
		if S.now - S.press.t > 0.06 then
			end_dent()
			S.press_free = S.now + 0.05
		end
	elseif S.now >= S.press_free then
		next_dent()
	end

	for car, t in pairs(touched) do
		if S.now - t > 1.0 or not exists(car) then
			touched[car] = nil
		elseif not (S.press and S.press.car == car) and not (state[car] and state[car].gone) then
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
	if not exists(ped) then S.alive = 0 return end
	-- Al cargar la partida no se toca nada durante unos segundos
	S.alive += dt
	if S.alive < WARMUP then return end
	step("empezar")
	if S.frozen and S.frozen ~= ped then unfreeze() end

	run_wheel(ped)

	local active = S.enabled and powered(ped)
	local can_crush = active and not flying(ped)
		and nat("PED::IS_PED_DEAD_OR_DYING", "h,b->b", ped, true) ~= true
		and nat("PED::IS_PED_IN_ANY_VEHICLE", "h,b->b", ped, true) ~= true
	if Aplastar.tick(ped, dt, can_crush) then return end
	if S.was_active and not active then
		nat("PED::SET_PED_CAN_RAGDOLL", "h,b->", ped, true)
		nat("PED::SET_PED_CAN_RAGDOLL_FROM_PLAYER_IMPACT", "h,b->", ped, true)
		for car, c in pairs(state) do
			if c.car and not c.gone and exists(car) then calm(car, false) end
		end
		table.clear(queue)
		vise.log("inamovible: en reposo")
	end
	S.was_active = active

	for _, key in ipairs(FREE_KEYS) do
		if vise.input.is_down(key) then S.free_for = 2.0 end
	end
	S.free_for = math.max(0, S.free_for - dt)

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

	S.scan_in -= dt
	if S.scan_in <= 0 then
		S.scan_in = 0.1
		scan(ped, p)
		-- La prensa tarda en aparecer: se pide en cuanto hay un coche cerca
		if #S.cars > 0 then prepare_press(p) end
	end

	local walking = moving()
	Peds.tick(ped, p, fx, fy, walking, dt)
	local ahead = {p[1] + fx * 0.6, p[2] + fy * 0.6, p[3]}
	local touching, roof = false, nil

	for _, car in ipairs(S.cars) do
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

			if close and closing > INCOMING and not S.press then
				-- Le embisten: el coche se para en seco y se abolla
				set_velocity(car, 0, 0, vz)
				crush(car, ped, o)
			elseif over or (walking and close) then
				-- Solo atraviesa en modo de subirse a coches, o si ya está metido dentro del coche
				local within = o[1] > s.lo[1] and o[1] < s.hi[1] and o[2] > s.lo[2] and o[2] < s.hi[2]
				if S.climb or within then ghost(ped, car) end
				if contact then
					touching = true
					touched[car] = S.now
					-- Empujar: el coche se aparta algo mas rapido de lo que él anda
					if walking and not S.climb and not (S.press and S.press.car == car) then
						local px, py = velocity(ped)
						local push = math.clamp(math.sqrt(px * px + py * py) + 0.3, PUSH_SPEED, MAX_CAR_SPEED)
						nat("PHYSICS::ACTIVATE_PHYSICS", "h->", car)
						set_velocity(car, fx * push, fy * push, vz)
					end
					if walking then crush(car, ped, o) end
					if over and S.climb then
						-- Altura a la que pisa: cada golpe hunde el techo un poco mas
						local hits = state[car] and state[car].hits or 0
						local top = world(car, o[1], o[2], s.hi[3] - math.min(hits * 0.12, 0.6))
						if top then roof = math.max(roof or top[3], top[3]) end
					end
				end
			end
		end
	end

	S.look_in -= dt
	if walking then
		if S.look_in <= 0 then
			S.look_in = 0.05
			look_ahead(ped, p, fx, fy)
		end
		for _, e in ipairs(S.things) do
			if exists(e) then
				ghost(ped, e)
				knock(e, ped, fx, fy)
			end
		end
	else
		S.things = {}
	end

	if touching then S.contact_t = S.now end
	for car, till in pairs(shield) do
		if S.now > till or not exists(car) then shield[car] = nil else ghost(ped, car) end
	end
	-- Si algo le empuja hacia atrás, hacia arriba o muy rápido, se anula
	if S.now - S.contact_t < 0.6 and S.free_for <= 0 then
		local vx, vy, vz = velocity(ped)
		if vx * fx + vy * fy < -0.8 or vx * vx + vy * vy > 81 or vz > 3.5 then
			local v = walking and 1.5 or 0
			set_velocity(ped, fx * v, fy * v, math.min(vz, 0))
			step("frenado un empujón contra el personaje")
		end
	end

	-- Subir por encima del coche en vez de atravesarlo
	-- Mientras la prensa mueve el coche, se mantiene la altura anterior
	if not (S.climb and roof) then
		S.roof_z = nil
	elseif not S.roof_z then
		S.roof_z = roof
	elseif not S.press then
		S.roof_z += (roof - S.roof_z) * math.min(1, dt * 6)
	end
	if S.climb and roof then
		for car in pairs(touched) do
			if not (S.press and S.press.car == car) then
				nat("ENTITY::SET_ENTITY_ANGULAR_VELOCITY", "h,v3->", car, 0, 0, 0)
			end
		end
		unfreeze()
		local _, _, vz = velocity(ped)
		local gap = S.roof_z + 1.0 - p[3]
		local up = math.abs(gap) < 0.05 and 0 or math.clamp(gap * 5, -1.5, 3)
		if walking then
			set_velocity(ped, fx * 1.6, fy * 1.6, up)
		else
			set_velocity(ped, 0, 0, math.max(up, math.min(vz, 0)))
		end
		return
	end

	-- Quieto: congelado, todo choca contra él como contra un muro
	if not walking and not touching and S.free_for <= 0
		and nat("ENTITY::IS_ENTITY_IN_AIR", "h->b", ped) ~= true then
		freeze(ped)
	else
		unfreeze()
	end
end)

vise.on_unload(function()
	Aplastar.stop()
	unfreeze()
	if S.press then end_dent() end
	if S.ball and exists(S.ball) then nat("OBJECT::DELETE_OBJECT", "buf->", buffer.fromstring(S.ball)) end
	local ped = nat("PLAYER::PLAYER_PED_ID", "->h")
	if valid(ped) then
		nat("PED::SET_PED_CAN_RAGDOLL", "h,b->", ped, true)
		nat("PED::SET_PED_CAN_RAGDOLL_FROM_PLAYER_IMPACT", "h,b->", ped, true)
	end
end)

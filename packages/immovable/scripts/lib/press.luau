--!nocheck
local S = require("@/state")
local C = require("@/config")
local DENT_SPEED = C.DENT_SPEED
local PRESS_MODEL = C.PRESS_MODEL
local U = require("@/util")
local collision = U.collision
local coords = U.coords
local exists = U.exists
local ghost = U.ghost
local nat = U.nat
local place = U.place
local set_velocity = U.set_velocity
local step = U.step
local velocity = U.velocity
local shield = S.shield

-- Prensa invisible: abolla de verdad la chapa -----------------------------
local function prepare_press(p)
	if S.ball and exists(S.ball) then return end
	S.ball = nil
	-- Primero mirar si ya ha aparecido el que se pidió
	if S.ball_at then
		for _, mission in ipairs({true, false}) do
			local e = nat("OBJECT::GET_CLOSEST_OBJECT_OF_TYPE", "v3,f32,u64,u64,b->h",
				S.ball_at[1], S.ball_at[2], S.ball_at[3], 6.0, PRESS_MODEL, 0, mission)
			if exists(e) then
				S.ball = e
				step("prensa lista")
				nat("ENTITY::SET_ENTITY_VISIBLE", "h,b->", e, false)
				collision(e, false)
				nat("ENTITY::FREEZE_ENTITY_POSITION", "h,b->", e, true)
				return
			end
		end
	end
	if S.now - S.ball_asked > 6 then
		S.ball_asked, S.ball_at = S.now, {p[1], p[2], p[3] + 40}
		step("crear la prensa invisible")
		nat("VISE::_CREATE_OBJECT", "u64,v3,b->i32", PRESS_MODEL, S.ball_at[1], S.ball_at[2], S.ball_at[3], true)
	end
end

-- dir: hacia donde va el golpe (de fuera hacia dentro del coche)
local function start_dent(car, ped, at, dir)
	if S.press or not (S.ball and exists(S.ball)) then return end
	local p = coords(car)
	local rx, ry, rz = nat("ENTITY::GET_ENTITY_ROTATION", "h,i32->v3", car, 2)
	if not (p and rx) then return end
	local vx, vy, vz = velocity(car)
	step("abollar un coche con la prensa")
	local bent = nat("VEHICLE::_GET_VEHICLE_PERMANENT_DEFORMATION", "h->f32", car)
	S.press = {bent = bent, car = car, pos = p, rot = {rx, ry, rz}, vel = {vx, vy, vz}, t = S.now, ped = ped, dir = dir}
	ghost(S.ball, ped)
	ghost(car, ped)
	shield[car], S.contact_t = S.now + 0.3, S.now
	place(S.ball, at[1] - dir[1] * 0.3, at[2] - dir[2] * 0.3, at[3] - dir[3] * 0.3)
	collision(S.ball, true)
	nat("PHYSICS::ACTIVATE_PHYSICS", "h->", car)
	-- el coche sale lanzado contra la prensa
	set_velocity(car, -dir[1] * DENT_SPEED, -dir[2] * DENT_SPEED, -dir[3] * DENT_SPEED)
end

local function end_dent()
	local d = S.press
	S.press = nil
	if S.ball and exists(S.ball) then
		collision(S.ball, false)
		place(S.ball, d.pos[1], d.pos[2], d.pos[3] + 40)
	end
	if not exists(d.car) then return end
	local q = coords(d.car)
	S.dents += 1
	if S.dents <= 30 then
		local n, car, before, rose = S.dents, d.car, d.bent, q and q[3] - d.pos[3] or 0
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

return {prepare_press = prepare_press, start_dent = start_dent, end_dent = end_dent}

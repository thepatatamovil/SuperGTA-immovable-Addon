--!nocheck
local S = require("@/state")
local C = require("@/config")
local KNOCK_FORCE = C.KNOCK_FORCE
local OBJECTS = C.OBJECTS
local STIFFNESS = C.STIFFNESS
local VEHICLES = C.VEHICLES
local U = require("@/util")
local exists = U.exists
local nat = U.nat
local step = U.step
local Pr = require("@/probe")
local probe = Pr.probe
local V = require("@/vehicles")
local hold = V.hold
local models = S.models
local seen = S.seen
local soft = S.soft
local state = S.state
local told_faces = S.told_faces

-- Tumbar farolas y objetos ------------------------------------------------
local function knock(e, ped, fx, fy)
	local c = state[e]
	if c then return end
	state[e] = {hits = 1, last = S.now}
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
		if e and nat("ENTITY::IS_ENTITY_A_VEHICLE", "h->b", e) == true then seen[e] = S.now end
	end
	for _, z in ipairs({0, -0.6}) do
		for _, d in ipairs(DIRS) do
			note(probe(ped, {p[1], p[2], p[3] + z}, {p[1] + d[1] * 4.5, p[2] + d[2] * 4.5, p[3] + z}, VEHICLES))
		end
	end
	note(probe(ped, {p[1], p[2], p[3]}, {p[1], p[2], p[3] - 2.5}, VEHICLES))
	S.cars = {}
	for e in pairs(soft) do
		if not exists(e) then soft[e], told_faces[e] = nil, nil end
	end
	for e, t in pairs(seen) do
		if S.now - t < 2.0 and exists(e) then
			table.insert(S.cars, e)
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
		if S.now - c.last > 60 or not exists(e) then
			state[e] = nil
		elseif c.car and not c.gone and S.now - c.last < 4 then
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
	S.things = {}
	local found = {}
	for _, z in ipairs({-0.7, -0.3, 0.2}) do
		for _, side in ipairs({0, 0.15, -0.15, 0.3, -0.3}) do
			local a = {p[1] - fy * side, p[2] + fx * side, p[3] + z}
			local e, solid = probe(ped, a, {a[1] + fx * 1.2, a[2] + fy * 1.2, a[3]}, OBJECTS)
			if solid then step("delante hay algo sólido sin entidad: eso no se puede tumbar") end
			if e and e ~= S.ball and not found[e] then
				found[e] = true
				note_thing(e)
				if nat("ENTITY::IS_ENTITY_AN_OBJECT", "h->b", e) == true
					and nat("ENTITY::IS_ENTITY_ATTACHED", "h->b", e) ~= true then
					table.insert(S.things, e)
				end
			end
		end
	end
end

return {knock = knock, scan = scan, look_ahead = look_ahead}

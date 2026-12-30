--!nocheck
local S = require("@/state")
local C = require("@/config")
local DOWN_GRACE = C.DOWN_GRACE
local PED_PUSH = C.PED_PUSH
local STOMP_EVERY = C.STOMP_EVERY
local STOMP_REACH = C.STOMP_REACH
local TORSO_SPLIT = C.TORSO_SPLIT
local U = require("@/util")
local coords = U.coords
local decor = U.decor
local exists = U.exists
local game_list = U.game_list
local ghost = U.ghost
local joaat_i32 = U.joaat_i32
local may = U.may
local nat = U.nat
local set_velocity = U.set_velocity
local step = U.step
local velocity = U.velocity
local W = require("@/world")
local knock = W.knock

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
		k.seen = S.now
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
		if S.now - k.knocked < 1.5 then return end
		k.knocked = S.now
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
			next_cut = S.now + STOMP_EVERY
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
				if S.now - k.seen > 30 or not exists(e) then known[e] = nil end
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
			elseif down and S.now - k.knocked > DOWN_GRACE and S.now >= next_cut and d < 1.4 then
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

return {Peds = Peds}

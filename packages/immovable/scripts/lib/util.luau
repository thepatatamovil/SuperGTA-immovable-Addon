--!nocheck
local S = require("@/state")
local told = S.told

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
	if S.frozen == ped then return end
	nat("ENTITY::FREEZE_ENTITY_POSITION", "h,b->", ped, true)
	S.frozen = ped
end

local function unfreeze()
	if valid(S.frozen) then nat("ENTITY::FREEZE_ENTITY_POSITION", "h,b->", S.frozen, false) end
	S.frozen = nil
end

local function moving()
	if S.wheel_open then return false end
	local i = vise.input
	if i.is_down(0x57) or i.is_down(0x41) or i.is_down(0x53) or i.is_down(0x44) then return true end
	return math.abs(i.pad_axis("LX")) + math.abs(i.pad_axis("LY")) > 0.2
end

return {step = step, may = may, nat = nat, valid = valid, exists = exists, coords = coords, velocity = velocity, set_velocity = set_velocity, place = place, collision = collision, ghost = ghost, game_list = game_list, joaat_i32 = joaat_i32, decor = decor, flying = flying, powered = powered, freeze = freeze, unfreeze = unfreeze, moving = moving}

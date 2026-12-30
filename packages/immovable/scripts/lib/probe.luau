--!nocheck
local S = require("@/state")
local U = require("@/util")
local exists = U.exists
local nat = U.nat
local sizes = S.sizes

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

return {at_b = at_b, probe = probe, size = size, offset = offset, world = world, inside = inside}

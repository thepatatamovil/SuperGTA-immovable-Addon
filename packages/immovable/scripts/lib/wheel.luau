--!nocheck
local S = require("@/state")
local C = require("@/config")
local AIM_DEGREES = C.AIM_DEGREES
local VEHICLES = C.VEHICLES
local WHEEL_KEY = C.WHEEL_KEY
local WHEEL_PAD = C.WHEEL_PAD
local U = require("@/util")
local coords = U.coords
local flying = U.flying
local nat = U.nat
local powered = U.powered
local step = U.step
local Pr = require("@/probe")
local probe = Pr.probe
local A = require("@/actions")
local ITEMS = A.ITEMS
local Ct = require("@/controls")
local block_controls = Ct.block_controls

-- Rueda: abrir, apuntar, elegir y dibujar
local open, picked, opened_at, shut_at, next_look = false, nil, 0, -9, 0
local cx, cy, last, in_degrees = 0, 0, nil, false
local ctx, view = {}, nil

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

-- lo que hay delante se vuelve a mirar mientras la rueda sigue abierta
local function look(ped)
	ctx.ped = ped
	ctx.free = powered(ped) and not flying(ped)
		and nat("PED::IS_PED_IN_ANY_VEHICLE", "h,b->b", ped, true) ~= true
	ctx.near = car_ahead(ped, 4)
	ctx.target = car_ahead(ped, 25)
end

-- El ratón y el stick derecho giran la cámara: ese giro mueve el punto
local function aim()
	local pitch, _, yaw = nat("CAMERA::GET_GAMEPLAY_CAM_ROT", "i32->v3", 2)
	if not pitch then return end
	if math.abs(yaw) > 3.2 or math.abs(pitch) > 1.6 then in_degrees = true end
	if last then
		local k = in_degrees and 1 or 180 / math.pi
		local full = in_degrees and 360 or 2 * math.pi
		cx -= ((yaw - last[2] + full / 2) % full - full / 2) * k / AIM_DEGREES
		cy -= (pitch - last[1]) * k / AIM_DEGREES
		local l = math.sqrt(cx * cx + cy * cy)
		if l > 1 then cx, cy = cx / l, cy / l end
	end
	last = {pitch, yaw}
end

local function sector()
	local l = math.sqrt(cx * cx + cy * cy)
	if l < (picked and 0.25 or 0.35) then return nil end
	local step = 2 * math.pi / #ITEMS
	local a = (math.atan2(cy, cx) + math.pi / 2) % (2 * math.pi)
	-- no salta a la de al lado hasta pasar bien el borde
	if picked then
		local off = (a - (picked - 1) * step + math.pi) % (2 * math.pi) - math.pi
		if math.abs(off) < step * 0.62 then return picked end
	end
	return math.floor(a / step + 0.5) % #ITEMS + 1
end

local function snapshot()
	local list = {}
	for k, item in ipairs(ITEMS) do
		local ok, why = item.check(ctx)
		list[k] = {text = item.label(ctx), ready = ok, why = why}
	end
	view = {list = list, picked = picked, x = cx, y = cy, grow = math.min(1, (S.now - opened_at) / 0.12)}
end

local function close()
	open, view, shut_at = false, nil, S.now
	S.wheel_open = false
end

local function tick(ped)
	local down = held()
	local dead = nat("PED::IS_PED_DEAD_OR_DYING", "h,b->b", ped, true) == true
	if down and not open and not dead then
		open, S.wheel_open, opened_at, next_look = true, true, S.now, 0
		cx, cy, last, picked = 0, 0, nil, nil
	end
	-- también un momento después de cerrar, para que no se cuele la tecla
	if open or S.now - shut_at < 0.3 then block_controls() end
	if not open then return end
	if dead then close() return end

	if S.now >= next_look then
		next_look = S.now + 0.1
		look(ped)
	end
	if down then
		aim()
		picked = sector()
		snapshot()
		return
	end
	local item = picked and ITEMS[picked]
	close()
	if item and item.check(ctx) then
		vise.log("inamovible: rueda: " .. item.label(ctx))
		item.run(ctx)
	end
end

local function label(text, x, y, r, g, b, a)
	local w, h = vise.ui.measure_text(text)
	vise.ui.draw_text(x - w / 2, y - h / 2, text, r, g, b, a)
end

local function box(x, y, w, h, round, r, g, b, a)
	vise.ui.draw_rect(x - w / 2, y - h / 2, w, h, r, g, b, a, round)
end

-- corre en el hilo de dibujo: solo usa la foto, nunca llama al juego
local function draw()
	local v = view
	if not v then return end
	local W, H = vise.ui.viewport_size()
	local x, y, fade = W / 2, H / 2, v.grow
	local R = H * 0.22 * (0.85 + 0.15 * fade)
	box(x, y, R * 3.1, R * 3.1, R * 1.55, 0.06, 0.06, 0.07, 0.55 * fade)
	box(x, y, R * 1.0, R * 1.0, R * 0.5, 0.13, 0.13, 0.14, 0.95 * fade)
	for k, item in ipairs(v.list) do
		local a = -math.pi / 2 + (k - 1) * 2 * math.pi / #v.list
		local bx, by = x + math.cos(a) * R, y + math.sin(a) * R
		local on = v.picked == k
		local s = on and 1.12 or 1
		local r, g, b = 0.16, 0.16, 0.17
		if on then
			if item.ready then r, g, b = 0.98, 0.76, 0.08 else r, g, b = 0.32, 0.32, 0.33 end
		end
		box(bx, by, H * 0.2 * s, H * 0.056 * s, 6, r, g, b, 0.96 * fade)
		local c = (on and item.ready) and 0.05 or (item.ready and 0.94 or 0.45)
		label(item.text, bx, by, c, c, c, fade)
	end
	box(x + v.x * R * 0.4, y + v.y * R * 0.4, H * 0.014, H * 0.014, H * 0.007, 0.98, 0.76, 0.08, fade)
	local it = v.picked and v.list[v.picked]
	label(it and (it.ready and "Suelta para usar" or "No disponible") or "Cancelar", x, y, 0.94, 0.94, 0.94, fade)
	-- el motivo va debajo de la rueda, donde cabe entero
	if it and not it.ready and it.why then label(it.why, x, y + R * 1.35, 0.98, 0.76, 0.08, fade) end
end

if vise.ui and vise.ui.on_hud then
	vise.ui.on_hud(draw)
else
	vise.log("inamovible: este VISE no puede dibujar la rueda")
end

return {tick = tick}

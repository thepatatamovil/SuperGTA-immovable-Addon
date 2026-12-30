--!nocheck
local S = require("@/state")
local U = require("@/util")
local exists = U.exists
local nat = U.nat
local V = require("@/vehicles")
local calm = V.calm
local H = require("@/hold")
local Aplastar = H.Aplastar

-- Acciones de la rueda. Para añadir una: otra fila en ITEMS.
--   label(ctx) -> texto      check(ctx) -> true, o false y el motivo
--   run(ctx)   -> lo que hace al soltar
local function car_free(ctx)
	if not S.enabled then return false, "El mod está desactivado" end
	if not ctx.free then return false, "Necesitas poderes y estar a pie" end
	return true
end

local ITEMS = {
	{label = function() return Aplastar.busy() and "Soltar coche" or "Aplastar coche" end,
		check = function(ctx)
			if Aplastar.busy() then return true end
			local ok, why = car_free(ctx)
			if not ok then return false, why end
			if not ctx.near then return false, "No hay coche delante" end
			return true
		end,
		run = function() Aplastar.toggle() end},
	{label = function() return "Lanzar coche" end,
		check = function()
			if Aplastar.busy() then return true end
			return false, "No llevas ningún coche"
		end,
		run = function(ctx) Aplastar.throw(ctx.ped) end},
	{label = function() return "Explotar coche" end,
		check = function(ctx)
			if Aplastar.busy() then return false, "Suéltalo primero" end
			local ok, why = car_free(ctx)
			if not ok then return false, why end
			if not ctx.target then return false, "No hay coche delante" end
			return true
		end,
		run = function(ctx)
			if not exists(ctx.target) then return end
			calm(ctx.target, false)
			nat("VEHICLE::EXPLODE_VEHICLE", "h,b,b,h->", ctx.target, true, false, ctx.ped)
		end},
	{label = function() return S.climb and "Atravesar coches" or "Subir a coches" end,
		check = function()
			if not S.enabled then return false, "El mod está desactivado" end
			return true
		end,
		run = function() S.climb = not S.climb end},
	{label = function() return S.enabled and "Desactivar" or "Activar" end,
		check = function() return true end,
		run = function() S.enabled = not S.enabled end},
}

return {ITEMS = ITEMS}

--!nocheck
local U = require("@/util")
local nat = U.nat

-- La rueda debe capturar todos los botones de juego para que los clics del
-- ratón no disparen, golpeen, apunten ni activen menús por debajo.
-- Se deja libre únicamente la mirada: wheel.luau usa el giro de cámara
-- como entrada analógica para seleccionar un sector.
local LOOK_LR = vise.joaat("INPUT_LOOK_LR")
local LOOK_UD = vise.joaat("INPUT_LOOK_UD")

local function block_controls()
	for group = 0, 2 do
		nat("PAD::DISABLE_ALL_CONTROL_ACTIONS", "i32->", group)
	end
	-- Permitir solo mover la cámara para apuntar dentro de la rueda.
	nat("PAD::ENABLE_CONTROL_ACTION", "i32,u32,b->", 0, LOOK_LR, true)
	nat("PAD::ENABLE_CONTROL_ACTION", "i32,u32,b->", 0, LOOK_UD, true)
end

return {block_controls = block_controls}

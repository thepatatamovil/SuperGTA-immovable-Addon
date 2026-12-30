--!nocheck
local U = require("@/util")
local nat = U.nat

-- Controles del juego que se anulan con la rueda abierta.
-- La mirada no está en la lista: con ella se apunta.
local BLOCK = {0x4CF871D0, 0x0F39B3D4, 0x972F8D1E, 0xE8342FF2, 0x580C4473, 0xF1301666,
	0xAC4BD4F1, 0x8FFC75D6, 0xCEFD9220, 0x07CE1E61, 0xF84FA74F, 0xB2F377E8, 0xE30CD707,
	0xDE794E3E, 0xDB096B85, 0x06052D11, 0x7DCA9C75, 0xB73BCA77, 0xF19BE385, 0x9469BE68,
	0xCEE12B50, 0xD0842EDF, 0xF78D7337, 0x7F8D09B8, 0x9959A6F0, 0xF8982F00, 0xF63A17F9,
	0x26A18F47, 0x09A92B8B, 0xF6BB7378, 0x424BD2D2, 0xFEFAB9B4, 0x4D8FB4C1, 0xFDA83190,
	0xD9D0E1C0}
for _, name in ipairs({"PHONE", "MAP", "OPEN_WHEEL_MENU", "CHARACTER_WHEEL", "NEXT_WEAPON",
	"PREV_WEAPON", "SELECT_NEXT_WEAPON", "SELECT_PREV_WEAPON", "TOGGLE_HOLSTER", "MELEE_ATTACK",
	"MELEE_ATTACK_LIGHT", "MELEE_ATTACK_HEAVY", "ATTACK", "ATTACK2", "AIM", "ENTER", "JUMP",
	"RELOAD", "COVER", "DUCK", "SPRINT", "CONTEXT", "SPECIAL_ABILITY", "MOVE_LR", "MOVE_UD",
	"LOOK_BEHIND", "NEXT_CAMERA", "FRONTEND_PAUSE"}) do
	table.insert(BLOCK, vise.joaat("INPUT_" .. name))
end

local function block_controls()
	for _, h in ipairs(BLOCK) do nat("PAD::DISABLE_CONTROL_ACTION", "i32,u32,b->", 0, h, true) end
end

return {block_controls = block_controls}

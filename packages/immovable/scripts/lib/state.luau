--!nocheck
-- Datos que comparten los módulos
local S = {}
S.enabled, S.climb = true, false
S.look_in = 0
S.frozen, S.free_for, S.now, S.scan_in = nil, 0, 0, 0
S.cars, S.things = {}, {}
S.state = {}   -- por entidad: golpes dados, ultimo golpe
S.sizes = {}   -- medidas por modelo
S.press, S.ball, S.ball_asked, S.ball_at = nil, nil, -9, nil
S.was_active, S.dents, S.models = false, 0, {}
S.queue, S.press_free = {}, 0   -- abolladuras pendientes
S.soft = {}   -- coches ya ablandados
S.told_faces = {}   -- cara apuntada en el log por coche
S.touched = {}   -- coches que él ha tocado hace poco
S.shield = {}   -- coches que ahora mismo no pueden chocar con él
S.contact_t = -9   -- última vez que tocó un coche
S.roof_z = nil   -- altura suavizada al andar por encima
S.seen = {}   -- coches vistos hace poco
S.alive, S.told = 0, {}
S.wheel_open = false

return S

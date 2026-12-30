# Genera mods/stream/addon/inamovible_aplastar.zcd
# Uso: python crear_animacion.py <carpeta VISE>/scripts/stream-anim <salida>/mods/stream
import math, sys
sys.path.insert(0, sys.argv[1])
import zcd_write as z

FPS, APRETONES, FOTOGRAMAS = 30, 6, 24
# grados: (abierto, cerrado)
GIRO = (34, 8)      # giro local del brazo: el cierre acerca las manos al frente
CODO = (-40, -65)  # flexión progresiva del codo alrededor de -Z
BAJADA = -72       # Y negativo eleva el brazo hacia delante (eje local VISE)
MUNECA = -90       # giro de palma validado alrededor de +X

X, Y, Z = (1, 0, 0), (0, 1, 0), (0, 0, 1)
rot = lambda eje, g: z._axis_quat(eje, float(g))
mezcla = lambda par, k: par[0] + (par[1] - par[0]) * k

def cierre(f):
    """0 = brazos abiertos, 1 = cerrados. Mismo ritmo que el script Lua."""
    n = min(f // FOTOGRAMAS, APRETONES - 1)
    u = (f - n * FOTOGRAMAS) / FOTOGRAMAS
    a, b = n / APRETONES * 0.6, (n + 1) / APRETONES
    if u < 0.55:
        e = (u / 0.55) ** 3
    else:
        r = (0.6 * b - a) / (b - a)
        e = 1 - max(0.0, u - 0.75) / 0.25 * (1 - r)
    temblor = math.sin(f * 2.1) * 0.03 if 0.55 < u < 0.75 else 0.0
    return min(1.0, max(0.0, a + (b - a) * e + temblor))

claves = {}
for f in range(APRETONES * FOTOGRAMAS + 1):
    k = cierre(f)
    derecha = {
        "clavicle": z._CLAVICLE_REST,
        "upperarm": z._qmul(rot(Y, BAJADA), rot(Z, mezcla(GIRO, k))),
        "forearm": z._qmul(rot(X, 7), rot(Z, mezcla(CODO, k))),
        "hand": rot(X, MUNECA),
    }
    for hueso, q in derecha.items():
        q = z._canonicalize_quat(q)
        claves.setdefault("skel_r_" + hueso, []).append(list(q))
        # el lado izquierdo es el espejo: se invierten x e y
        claves.setdefault("skel_l_" + hueso, []).append([q[0], -q[1], -q[2], q[3]])

spec = {"dict": "inamovible_aplastar", "fps": FPS, "clips": [{
    "name": "aplastar", "frames": APRETONES * FOTOGRAMAS + 1,
    "tracks": [{"bone": h, "kind": "boneRotation", "keyframes": v} for h, v in claves.items()]}]}
blob, nombre, _ = z.compile_spec(spec)
z._write(sys.argv[2] + "/addon/" + nombre + ".zcd", blob)

# comprobación: posición de la muñeca derecha respecto al hombro (x lado, y frente, z alto)
for f in (0, int(APRETONES * FOTOGRAMAS - 24 * 0.4)):
    u, fo, h = (claves["skel_r_" + n][f] for n in ("upperarm", "forearm", "hand"))
    m = z.arm_pose_metrics(u, fo, h)
    print(f, "muñeca", [round(c, 2) for c in m["wrist"]], "palma", [round(c, 2) for c in m["palm"]])

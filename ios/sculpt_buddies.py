"""MarcoBuddy satin wardrobe | Blender 5.2, NumPy, SciPy.
Run offline with Python 3.13 and bpy 5.2, numpy and scipy. No Blender
dependencies are required by prepare_ios.py, the app or the CI build.
Set BUDDY to 1 (body), 2–10 (headwear), 11–18 (clothes), 19–21 (glasses)
or 22–24 (back). BUDDY_OUT specifies the output directory. Each accessory
binds to the same animated body and exports only its own weighted geometry.
Copy part-N.mesh.b64 to Resources/companions/marco_companion_N.mesh.b64.
For inventory thumbnails render 0_0_3_1 at SIZE=384 SAMPLES=9 then
downsample to 192x192 in Resources/avatars/buddy_item_N.png.
EXPORT=1 writes the mobile rig. SAVE=1 saves the animated .blend instead.
Additional arguments: yaw_pitch_closeup_frame, e.g. -35_5_0_60.
"""

import sys, os, math
import bpy
import numpy as np
from mathutils import Matrix, Vector
from scipy.interpolate import CubicSpline, PchipInterpolator
from pathlib import Path
from math import pi, sin, cos
from bpy import data as D, context as C, ops as O

O.wm.read_factory_settings(use_empty=True)
out = Path(os.environ.get("BUDDY_OUT", Path(__file__).resolve().parent / ".build" / "buddy-studio"))
out.mkdir(exist_ok=True, parents=True)
rng = np.random.default_rng(907)


def vec(x, y, z):
    return np.stack(np.broadcast_arrays(x, y, z), axis=-1)


def unit(x):
    return x / np.maximum(1e-9, np.linalg.norm(x, axis=-1, keepdims=True))


def blend(x):
    return np.array(x)[..., [0, 2, 1]] * [0.01, -0.01, 0.01]


def color(c):
    s = np.array(list(bytes.fromhex(c))) / 255
    return tuple(np.where(s < 0.04045, s / 12.92, ((s + 0.055) / 1.055) ** 2.4)) + (1.0,)


def node(t, n):
    return t.nodes.new("ShaderNode" + n)


def mat(name, c, r=0.55, metal=0, grain=0, fuzz=0):
    m = D.materials.new(name)
    m.use_nodes = True
    t = m.node_tree
    s = t.nodes.get("Principled BSDF")
    m.diffuse_color = color(c)
    s.inputs["Base Color"].default_value = color(c)
    s.inputs["Roughness"].default_value = r
    s.inputs["Metallic"].default_value = metal
    s.inputs["Sheen Weight"].default_value = fuzz
    if grain:
        tex = node(t, "TexNoise")
        tex.inputs["Scale"].default_value = grain
        tex.inputs["Detail"].default_value = 4
        bump = node(t, "Bump")
        bump.inputs["Strength"].default_value = 0.46
        bump.inputs["Distance"].default_value = 0.008
        t.links.new(tex.outputs["Fac"], bump.inputs["Height"])
        t.links.new(bump.outputs[0], s.inputs["Normal"])
    return m


def silk(name, q, m, parent):
    return geo(name, q, grid(q, False), m, parent)


def put(o, par, pos):
    pos = shape(pos)
    C.collection.objects.link(o)
    o.parent = par
    o.location = blend(pos) - (par["centre"] if par else np.zeros(3))
    o["centre"] = blend(pos).tolist()
    return o


def pivot(name, pos, par=None):
    o = put(D.objects.new(name, None), par, pos)
    o.empty_display_size = 0.055
    return o


def geo(name, p, f, m, par):
    data = D.meshes.new(name)
    data.from_pydata(blend(shape(p.reshape((-1, 3)))).tolist(), [], np.array(f).tolist())
    data.update()
    data.polygons.foreach_set("use_smooth", np.ones(len(data.polygons), bool))
    data.materials.append(m)
    obj = put(D.objects.new(name, data), par, (0, 0, 0))
    obj["piece"] = piece
    return obj


def grid(q, wrap=True, reverse=False):
    n, m = q.shape[:2]
    a = np.arange((n - 1) * m).reshape(n - 1, m)
    b = np.roll(a, -1, 1)
    if not wrap:
        a, b = a[:, :-1], b[:, :-1]
    f = np.stack([a, b, b + m, a + m], -1).reshape(-1, 4)
    return f[:, ::-1] if reverse else f


def oval(p, r, n=40, w=60):
    lon = np.arange(w)[None, :] * 2 * pi / w
    lat = np.linspace(-pi / 2 + 0.0001, pi / 2 - 0.0001, n)[:, None]
    return np.array(p) + np.array(r) * vec(np.sin(lon) * np.cos(lat), np.sin(lat), np.cos(lon) * np.cos(lat))


def ball(name, p, r, m, par):
    q = oval(p, r, 24, 36)
    return geo(name, q, grid(q), m, par)


def loft(rows, n=62, w=96, amin=-pi, amax=pi):
    k = np.array(rows, dtype=float)
    y = np.linspace(k[0, 0], k[-1, 0], n)[:, None]
    x, z, a, b = np.moveaxis(PchipInterpolator(k[:, 0], k[:, 1:])(y), -1, 0)
    th = np.linspace(amin, amax, w, endpoint=(amax - amin < 6.281))[None, :]
    return vec(x + a * np.sin(th), y, z + b * np.cos(th))


def pipe(name, pts, r, m, par, sides=12, n=42):
    pts = np.array(pts, dtype=float)
    ts = np.arange(len(pts))
    v = np.linspace(0, len(pts) - 1, n)
    p = CubicSpline(ts, pts, bc_type="natural")(v)
    t = unit(np.gradient(p, axis=0))
    a = unit(np.cross(t[0], np.eye(3)[np.argmin(abs(t[0]))]))
    U = []
    for di in t:
        a = unit(a - di * (di @ a))
        U.append(a)
    U = np.array(U)
    V = np.cross(t, U)
    rad = PchipInterpolator(ts, r)(v) if np.ndim(r) else np.full(len(v), r)
    angle = np.arange(sides)[None, :, None] * 2 * pi / sides
    q = p[:, None, :] + (U[:, None, :] * np.cos(angle) + V[:, None, :] * np.sin(angle)) * rad[:, None, None]
    if m:
        geo(name, q, grid(q), m, par)
    return q


# All objects are authored in one rest space, Y up and +Z facing the user.
# The same weights bend the source surfaces for Cycles and for SceneKit.
slot = int(os.environ.get("BUDDY", "1"))
assert 1 <= slot <= 24
piece = 1
# Mesh groups are authored around the same unclothed body. The output
# contains only the chosen item, with no baked face or extra animation.
look = {11: 2, 12: 3, 13: 4, 14: 5, 15: 7, 16: 8, 17: 9, 18: 10, 19: 9, 22: 2, 23: 7}.get(slot, slot)
floor_y = -107
center_y = 22


def shape(p):
    x, y, z = np.moveaxis(np.asarray(p, dtype=float), -1, 0)
    return vec(x, y, z)


def step(lo, hi, x):
    t = np.clip((x - lo) / (hi - lo), 0, 1)
    return t * t * (3.0 - 2.0 * t)


def tint(c):
    return np.array(color(c)[:3])


def mix(a, b, t):
    return a + (b - a) * np.asarray(t)[..., None]


def swatch(hexcode, rough=0.52, sheen=0.025, metal=0):
    return mat(hexcode, hexcode, rough, metal, 0, sheen)


def paint(o, linear):
    d = o.data
    attr = d.color_attributes.new(name="Pigment", type="FLOAT_COLOR", domain="POINT")
    attr.data.foreach_set(
        "color", np.column_stack([linear.reshape(-1, 3), np.ones(len(d.vertices))]).astype("f").ravel()
    )
    m = d.materials[0].copy()
    d.materials[0] = m
    t = m.node_tree
    c = node(t, "VertexColor")
    c.layer_name = "Pigment"
    t.links.new(c.outputs["Color"], t.nodes.get("Principled BSDF").inputs["Base Color"])
    return o


def squash(name, p, r, m, par, tilt=0):
    q = oval([0, 0, 0], r, 36, 48)
    a = math.radians(tilt)
    q = q @ np.array([[cos(a), sin(a), 0], [-sin(a), cos(a), 0], [0, 0, 1]]) + p
    return geo(name, q, grid(q), m, par)


def arch(name, p, r, m, par, u, v):
    a = np.linspace(0, 2 * pi, 61)[:, None]
    return pipe(name, p + np.cos(a) * u + np.sin(a) * v, r, m, par, 14, 90)


hips = pivot("Pelvis", (0, -71, -4))
spine = pivot("Sternum", (0, -57, 0), hips)
head = pivot("Neck", (0, 0, 0), spine)
tail = pivot("Tail", (0, -58, -32), hips)
ears = []
brows = []
lids = []
lower = []
gaze = []
arms = []
legs = []
jaw = pivot("Lower lip", (0, 21, 53), head)
smile_ctrl = pivot("Smile", (0, 25, 53), head)
for s in [-1, 1]:
    ears.append(pivot("Ear", (s * 34, 86, 0), head))
    brows.append(pivot("Brow", (s * 26, 67, 43), head))
    shoulder = pivot("Shoulder", (s * 47, -14, -1), spine)
    elbow = pivot("Elbow", (s * 59, -39, 6), shoulder)
    wrist = pivot("Wrist", (s * 63, -55, 12), elbow)
    arms.append((shoulder, elbow, wrist))
    hip = pivot("Hip", (s * 23, -72, -5), hips)
    knee = pivot("Knee", (s * 26, -92, 2), hip)
    ankle = pivot("Ankle", (s * 27, -108, 3), knee)
    legs.append((hip, knee, ankle))
base = "f9fcff"
coat = swatch(base, 0.395, 0.13)
skin_shader = coat.node_tree.nodes["Principled BSDF"]
skin_shader.inputs["Sheen Roughness"].default_value = 0.44
skin_shader.inputs["Specular IOR Level"].default_value = 0.46
skin_shader.inputs["Anisotropic"].default_value = 0.68
skin_shader.inputs["Subsurface Weight"].default_value = 0.102
skin_shader.inputs["Coat Weight"].default_value = 0.15
skin_shader.inputs["Coat Roughness"].default_value = 0.35
# Wide satin lobe plus a soft, directional thread glint. Surface directions
# come from the deformed mesh, so folds catch light as the camera moves.
weave = coat.node_tree
sheen = node(weave, "BsdfAnisotropic")
sheen.inputs["Color"].default_value = (0.145, 0.165, 0.19, 1)
sheen.inputs["Roughness"].default_value = 0.412
sheen.inputs["Anisotropy"].default_value = 0.49
sheen.inputs["Tangent"].default_value = (0, 0, 1)
add = node(weave, "AddShader")
weave.links.new(skin_shader.outputs[0], add.inputs[0])
weave.links.new(sheen.outputs[0], add.inputs[1])
weave.links.new(add.outputs[0], weave.nodes["Material Output"].inputs["Surface"])
skin_shader.inputs["Subsurface Scale"].default_value = 0.045
skin_shader.inputs["Subsurface Radius"].default_value = (1, 0.84, 0.78)
softWhite = swatch("fff5de")
dark = swatch("2b2232", 0.33)
plum = swatch("302a3c", 0.41)
plum.node_tree.nodes["Principled BSDF"].inputs["Specular IOR Level"].default_value = 0.25
apricot = swatch("fc9259", 0.48)
peach = swatch("ff897a", 0.38)
lip = swatch("351c20", 0.63)
lip.node_tree.nodes["Principled BSDF"].inputs["Specular IOR Level"].default_value = 0.09
metal = swatch("baafa6", 0.41, 0, 0.78)
spark = swatch("fffdfa", 0.23)
spark.node_tree.nodes["Principled BSDF"].inputs["Emission Color"].default_value = (1.0, 1.0, 1.0, 1.0)
spark.node_tree.nodes["Principled BSDF"].inputs["Emission Strength"].default_value = 0.65
gold = swatch("ffbe48", 0.33, 0.03, 0.33)
# Radius profile: hairless flowing silhouettes, including a single ghost cloak.
profile = np.array(
    [
        (-99, 0.2, 0.2),
        (-94, 39, 32),
        (-93, 62, 49),
        (-89, 70, 56),
        (-83, 68, 55),
        (-56, 61, 51),
        (-20, 59.5, 49),
        (11, 57.5, 49),
        (39, 56, 49),
        (54, 54.9, 48),
        (76, 52.5, 44),
        (94, 42, 38),
        (102, 33, 30),
        (108, 22, 20),
        (111, 11, 10),
        (112, 0.2, 0.2),
    ]
)
curve = PchipInterpolator(profile[:, 0], profile[:, 1:], extrapolate=True)


def relief(x, y):
    # Sculpt facial planes into the hull. The ogee profile of the cloth falls
    # in longitudinal folds, leaving cheek volume in front of the eye sockets.
    def lens(cx, cy, rx, ry):
        return np.exp(-(((np.abs(x) - cx) / rx) ** 2) - ((y - cy) / ry) ** 2)

    fold = 1.72 * np.cos(x * 0.171 + 0.48 * np.sin(y * 0.037)) + 0.78 * np.sin(x * 0.196 + y * 0.041)
    return (
        2.52 * lens(34, 28, 18, 13)
        - 3.62 * lens(25, 48, 11.5, 14)
        - 2.55 * lens(0, 23, 17, 9)
        + 1.44 * lens(0, 60, 10, 14)
        + fold * step(20, -18, y)
        + 3.05 * lens(42, -12, 10, 25)
        - 1.65 * lens(33, -15, 6, 27)
    )


def front(x, y):
    w, d = np.moveaxis(curve(y), -1, 0)
    return d * np.sqrt(np.clip(1 - (x / w) ** 2, 0.001, 1)) + relief(x, y)


v = np.linspace(0, pi, 130)[:, None]
y = profile[0, 0] + (profile[-1, 0] - profile[0, 0]) * (0.5 - 0.5 * np.cos(v))
w, d = np.moveaxis(curve(y), -1, 0)
u = np.linspace(-pi, pi, 220, endpoint=False)[None, :]
q = vec(w * np.sin(u), y, d * np.cos(u))
a = np.clip((-y - 4) / 85, 0, 1) ** 1.55 * step(0, 52, w)
q[:, :, 2] += relief(q[:, :, 0], y) * step(0, 18, q[:, :, 2])
# Curved pleats run around the body, softening toward the face.
grain = 7 * u + 1.22 * np.sin(u * 3 + y * 0.023) + 0.24 * np.sin(u * 4 - y * 0.041)
pleat = (3.75 * np.sin(grain + 0.45) + 1.04 * np.sin(2 * grain - 0.34)) * step(24, -44, y)
q[:, :, 2] += pleat * np.cos(u)
q[:, :, 0] += pleat * np.sin(u)
# Extend an unbroken bell-shaped mantle from the cheeks into the hem.
wings = step(18, -48, y) * step(-107, -69, y)
focus = np.exp(-(((np.cos(u) - 0.27) / 0.41) ** 2))
q[:, :, 0] += (22 * focus + 4) * np.sin(u) * wings
q[:, :, 2] += (12 * focus - 5 * np.cos(6 * u)) * wings
q[:, :, 2] -= 7.9 * np.exp(-(((np.cos(u) - 0.56) / 0.095) ** 2)) * step(6, -25, y) * step(-95, -48, y)
q[:, :, 1] -= 7 * focus * wings
q[:, :, 0] *= 1 + 0.077 * np.sin(6 * u) * a
q[:, :, 2] *= 1 + 0.09 * np.sin(6 * u) * a
q[:, :, 1] += a * (7 * np.sin(5 * u + 0.38) + 1.3 * np.cos(9 * u))
x, y, z = q.transpose(2, 0, 1)
pigment = np.broadcast_to(tint(base), q.shape)
facebase = coat
eyeY = 47.0
eyeX = 25.6
rouge = np.exp(-(((abs(x) - eyeX - 9) / 9.58) ** 2) - ((y - eyeY + 19.5) / 9.32) ** 2) * step(0, 26, z)
pigment = mix(pigment, tint(("ff9566")), rouge * 0.88)
# Soft ambient occlusion under the cuff and tongue. This is a vertex
# gradient, also visible in the app; it contains no image of the face.

mouth = np.exp(-np.square((x - 4) / 12) - np.square((y - 4) / 8)) * step(15, 45, z)
socket = np.hypot((abs(x) - eyeX) / 10.3, (y - eyeY) / 12.9)
shade = np.exp(-(((socket - 0.95) / 0.23) ** 2)) * step(18, 26, z) * step(39, 54, y)
pigment = pigment * (1 - 0.34 * shade - 0.65 * mouth - 0.097 * step(22, 52, x))[..., None]
clothBody = q.copy()
clothRows = q[:, :, 1].mean(axis=1)
paint(geo("Contour", q, grid(q), coat, spine), pigment)
for j, s in enumerate([-1, 1]):
    # Small glassy black eyes set into the cheeks with inset mobile lids.
    ex = s * eyeX
    ey = eyeY
    center = np.array([ex, ey, front(ex, ey) - ((2.4))])
    eye = pivot("Iris", center, head)
    gaze.append(eye)
    q = oval((0, 0, 0), (10.47, (14.7), 7.25), 40, 50)
    q[:, :, 2] -= s * q[:, :, 0] * 0.36
    geo("Eye", center + q, grid(q), plum, eye)
    ball("Catchlight", center + [-2.8 * s, 4.45, 7.4], (1.97, 2.3, 0.94), spark, eye)
    for upper in [True, False]:
        lid = pivot("Upper lid" if upper else "Lower lid", center, head)
        (lids if upper else lower).append(lid)
        lat = np.linspace(-0.006, pi * 0.497, 25)[:, None] * (1 if upper else -1)
        lon = np.linspace(-pi * 0.58, pi * 0.58, 48)[None, :]
        q = vec(10.5 * np.sin(lon) * np.cos(lat), 12.9 * np.sin(lat), 8.5 * np.cos(lon) * np.cos(lat))
        q[:, :, 2] -= s * q[:, :, 0] * 0.36
        if not upper:
            q = q[::-1]
        geo("Lid", q + center, grid(q, False), facebase, lid)
        if upper:
            pipe("Lash", q[0] + center + [0, 0, 0.22], 0.74, dark, lid, 10, 55)


# Expression controls are small, inset solids on the actual curved face.
def smile(width, level):
    u = np.linspace(-0.996, 0.996, 65)[None, :]
    t = np.linspace(0, 1, 21)[:, None]
    x = width * u
    y = level + 6.6 * u * u - 4.5 + (1 - u * u) ** 0.43 * (4.9 - 9.6 * t)
    p = vec(x, y, front(x, y) + 0.85)
    silk("Smile", p, lip, smile_ctrl)
    pipe("Lip edge", p[0], 0.61, lip, smile_ctrl, 10, 70)


smile(18.75, 24.3)
tongue = swatch("ff6735", 0.52)
q = loft(
    [
        (4.0, 0, 52, 0.07, 0.05),
        (4.55, 0, 52.7, 4.31, 2.55),
        (6.34, 0, 53.2, 7.25, 3.9),
        (9, 0, 53.45, 9.65, 4.52),
        (14.5, 0, 53.04, 11.12, 5.72),
        (18, 0, 52, 10.18, 4.6),
        (20.6, 0, 50, 8.48, 3.16),
        (21.4, 0, 48, 4.47, 1.86),
        (22.55, 0, 46.4, 0.15, 0.1),
    ],
    52,
    76,
)
x, y, z = np.moveaxis(q, -1, 0)
q[:, :, 1] += step(12, 21, y) * (1.31 - 2.35 * np.exp(-((x / 3.9) ** 2)))
q[:, :, 2] -= 1.46 * np.exp(-((x / 1.36) ** 2)) * step(7, 15, y) * step(50, 55, z)
q[:, :, 2] -= 0.013 * x * x
geo("Tongue", q, grid(q), tongue, jaw)


def knit(rows, palette, par, tilt=0):
    # A rolled checker cuff, separate from the domed crown. Yarns form
    # interlocking loops along the local tangents of the curved knitting.
    p = np.array(rows)
    N = 20

    def cap(t, h):
        a = 2 * pi * (t - 0.431 + 0.24 * step(3, 4, h)) / N
        y, r, d = np.moveaxis(PchipInterpolator(np.arange(len(p)), p)(h), -1, 0)
        ripple = 0.16 * np.cos(t * 12 * pi) + 0.12 * np.sin(pi * h) ** 2
        x = (r + ripple) * np.sin(a)
        z = -3 + (d + ripple) * np.cos(a)
        bulge = 3.25 * np.sin(pi * step(0.83, 1.88, h)) + 1.08 * np.sin(pi * step(2.03, 3.05, h))
        bulge += 3.6 * step(4.41, 6.22, h) * step(8.96, 6.3, h)
        y -= 2.51 * step(1.76, 1, h) * step(0.52, 1, h)
        y = y + 0.46 * np.sin(6 * a - 0.4)
        # Follow an actual circular return at the bottom of the roll.

        hf = step(1.92, 1.42, h)
        axis = (h - 1.02) * pi * 0.80
        y = y * (1 - hf) + hf * (73.48 + 10.75 * (1.0 - np.cos(axis)) + 0.31 * np.sin(5 * a))
        extra = hf * ((53.9 + 8.21 * np.sin(axis)) - r - bulge)
        x += np.sin(a) * extra
        z += np.cos(a) * extra
        x += np.sin(a) * bulge
        z += np.cos(a) * bulge
        sag = 1 - 0.29 * step(1, 3, h) - 0.71 * step(4, 8.7, h)
        return vec(
            x + 0.03 * (y - 91),
            y
            + 3.88
            + tilt * x
            - 26.45 * np.sin(a) ** 2 * sag
            - 0.64 * np.cos(4 * a - 0.6)
            + 1.02 * np.sin(a * 2) * sag,
            z,
        )

    t = (np.arange(N)[:, None] + np.linspace(0.001, 0.999, 9)).reshape(1, -1)
    h = (np.arange(len(p) - 1)[:, None] + np.linspace(0.001, 0.999, 8)).reshape(-1, 1)
    band = cap(t, h)
    mat0 = mat("Knit", "fff8e6", 0.8, 0, 140, 0.08)

    def check(t, h):
        c = np.where((t.astype(int) + h.astype(int) + (h >= 4)) % 2 == 0, 0.0, 1.0)
        return mix(tint(palette[0]), tint(palette[1]), c)

    paint(geo("Knit", band, grid(band), mat0, par), check(t, h) * 0.62)
    # Build tubular yarn directly on the cap, including the rear seam.
    # Identical loops are retained for mobile. Sample fewer steps around
    # each strand at export to keep the model inside 16-bit mesh batches.
    for k in range(0, len(p) - 1):
        if k == 3:
            continue
        ncols = [7, 7, 7, 0, 6, 6, 5, 4, 3, 2][k]
        nrows = [4, 7, 6, 0, 5, 4, 4, 3, 3, 2][k]
        w = 2 * pi * p[k, 1] / (N * ncols)
        m = mat("Cable knit", "faf5ee", 0.8, 0, 60, 0.15)
        lon, lat = np.meshgrid((np.arange(ncols * N) + 0.5) / ncols, k + (np.arange(nrows) + 0.53) / nrows)
        lon, lat = lon.ravel()[:, None], lat.ravel()[:, None]
        # The thread dips under the next loop at both ends.
        a = np.linspace(-1, 1, 13)[None, :]
        u = lon + (0.165 * np.sin(a * pi * 1.26) + a * 0.46) / ncols
        v = lat + (0.76 - 1.34 * a * a) / nrows
        v = v.clip(k + 0.002, k + 0.998)
        mid = cap(u, v)
        du = unit(cap(u + 0.001, v) - cap(u - 0.001, v))
        dv = unit(cap(u, v + 0.0005) - cap(u, v - 0.0005))
        normal = unit(np.cross(du, dv))
        mid += normal * (0.41 + 0.33 * np.sin(a * 2 * pi) - 0.68 * a**6 + rng.normal(0, 0.036, v.shape))[..., None]
        if os.environ.get("EXPORT"):
            mid = mid[:, ::2]
            normal = normal[:, ::2]
        axis = unit(np.gradient(mid, axis=1))
        tangent = unit(np.cross(normal, axis))
        normal = unit(np.cross(axis, tangent))
        sides = 4 if os.environ.get("EXPORT") else 7
        th = np.arange(sides)[None, None, :, None] * (2 * pi / sides)
        rad = np.clip(0.358 * w, 0.38, 0.958)
        pts = mid[:, :, None, :] + rad * (normal[:, :, None, :] * np.cos(th) + tangent[:, :, None, :] * np.sin(th))
        idx = grid(pts[0])
        f = np.vstack([idx + j * pts.shape[1] * sides for j in range(len(pts))])
        obj = geo("Yarn", pts.reshape(-1, 3), f, m, par)
        obj["loops"] = len(pts)
        obj["stride"] = pts.shape[1] * sides
        contact = 0.98 - 0.54 * np.exp(-(((lat - 1.01) / 0.28) ** 2)) - 0.18 * np.exp(-(((lat - 4.0) / 0.32) ** 2))
        dyes = check(lon, lat) * contact[..., None] * rng.uniform(0.79, 1.08, (len(pts), 1, 1))
        paint(obj, np.broadcast_to(dyes, (len(pts), pts.shape[1] * sides, 3)))


if look == 6:
    piece = 6
    knit(
        [
            (80, 47, 43),
            (74.8, 55, 50),
            (91.4, 61.3, 57.5),
            (107, 53.9, 49.7),
            (105, 46, 41),
            (117, 43.9, 40.2),
            (126, 41.5, 36),
            (132, 35, 30),
            (137, 25, 23),
            (141, 14, 13),
            (142, 0.47, 0.42),
        ],
        ("fff6e5", "151413"),
        head,
        -0.024,
    )
    # Bent wire and rolled eye, seated on the right side of the fold.
    pinpath = [
        (27, 94, 49.6),
        (23, 96, 51.1),
        (23.4, 99, 50.2),
        (26.5, 100.8, 49.1),
        (30, 98.3, 47.9),
        (39, 91.7, 44.7),
        (49, 83.4, 36.6),
        (52.1, 80, 32.7),
        (51.8, 78.2, 33),
        (50, 78.4, 35.3),
        (41, 84, 42.4),
        (31, 91, 48),
        (27, 94, 49.6),
    ]
    pinpath = [(x, y + 2.2, z + 0.43) for x, y, z in pinpath]
    arch(
        "Coil",
        np.array([26, 99.2, 51.33]),
        1.27,
        metal,
        head,
        np.array([3.47, 0, -1.59]),
        np.array([0, 3.74, -0.76]),
    )
    pipe("Safety pin", pinpath, 1.03, metal, head, 14, 100)
    pipe(
        "Clasp",
        [(52.4, 81.2, 33.3), (51.7, 81.1, 35), (46.9, 83.9, 39.8), (45.8, 85, 40.5)],
        [1.1, 2.04, 2.08, 0.7],
        metal,
        head,
        22,
        32,
    )


def crown_badge(p, r, m, par):
    a = np.linspace(0, 2 * pi, 80, endpoint=False)[None, :] + pi / 2
    lat = np.linspace(-pi / 2 + 0.001, pi / 2 - 0.001, 24)[:, None]
    d = (0.76 - 0.168 * np.sin(5 * a + pi / 2)) * np.cos(lat)
    geo(
        "Badge",
        p + vec(r * d * np.cos(a), r * d * np.sin(a), 0.33 * r * np.sin(lat)),
        grid(a + lat, True, True),
        m,
        par,
    )


# Little screening room | hand shaped costumes in the ghost's rest space
def cloth(hexcode, rough=0.65):
    m = mat("Soft twill", hexcode, rough, 0, 210, 0.16)
    t = m.node_tree
    b = t.nodes["Principled BSDF"]
    b.inputs["Sheen Roughness"].default_value = 0.54
    b.inputs["Specular IOR Level"].default_value = 0.21
    return m


ink = cloth("201e44")
midnight = cloth("332c58")
pearl = swatch("fff3d1", 0.48)
gild = swatch("ffbc58", 0.36, 0.06, 0.69)
rose = cloth("a72f49")


def facet(p, rad, mat0=gild, par=head, long=1.25):
    lat = np.linspace(-pi / 2 + 0.001, pi / 2 - 0.001, 25)[:, None]
    a = np.linspace(0, pi * 2, 40, endpoint=False)[None, :]
    d = (0.675 + 0.3 * np.cos(a * 4) + 0.06 * np.cos(a * 8)) * rad * np.cos(lat)
    q = vec(d * np.cos(a), long * d * np.sin(a), 0.21 * rad * np.sin(lat)) + p
    return geo("Badge", q, grid(q, True, True), mat0, par)


def trim(tag, path, diam, mat0, par=head, steps=102):
    v = np.linspace(-pi, pi, steps)[:, None]
    pipe(tag, path(v).reshape(-1, 3), diam, mat0, par, 12, steps)


def hat(rows, material, curve=0.0, tilt=0.0):
    q = loft(rows, 69, 144)
    x, y, z = q.transpose(2, 0, 1)
    y += tilt * x - curve * (x / 58) ** 2 * step(130, 79, y)
    return q


def skirt(x, t, length, ruffle, phase):
    # Sample the pleated coat, clear the contour and follow its bend.
    y = (
        -11
        - (length + 4.1 * np.cos(x * ruffle) + 2.3 * np.sin(x * 5) + 1.5 * np.sin(x) ** 2) * t
        - 6 * np.cos(x) ** 2
        + phase
        + 1.32 * np.sin(3 * x)
    )
    # Tuck the entire upper edge into the lower collar, including the back.
    # Fade the correction before the hem so its trim and folds keep their shape.
    neck = -11 - 5 * np.cos(x) + 2.2 * np.sin(3 * x + 0.2) + 1.5 * np.sin(2 * x)
    rim = -11 - 6 * np.cos(x) ** 2 + phase + 1.32 * np.sin(3 * x)
    y += (neck - rim) * (1 - t) ** 2
    radius = 3.85 + 3.5 * t + 1.96 * np.cos(x * 12) * t
    return tailored(x, y, radius)


def tailored(x, y, radius):
    y, x = np.broadcast_arrays(y, x)
    if x.ndim == 0:
        return tailored(x.reshape(1), y.reshape(1), radius).reshape(3)

    from scipy.ndimage import map_coordinates

    a = (x + pi) * 220 / (2 * pi)
    b = np.interp(y, clothRows, np.arange(len(clothRows)))
    c = np.stack(
        [
            map_coordinates(np.pad(clothBody[:, :, i], ((0, 0), (0, 1)), mode="wrap"), [b, a], order=1)
            for i in (0, 2)
        ],
        -1,
    )
    return vec(c[..., 0] + radius * np.sin(x), y, c[..., 1] + radius * np.cos(x))


def bodycape(col, edge, goldtrim=True, length=41, ruffle=6, offset=0):
    x = np.linspace(-pi, pi, 168, endpoint=False)[None, :]
    t = np.linspace(0, 1, 56)[:, None]

    def cape(x, t):
        return skirt(x, t, length, ruffle, offset)

    q = cape(x, t)
    obj = geo("Cape", q, grid(q, True, True), col, spine)
    if goldtrim:
        trim("Cape braid", lambda v: cape(v, 1), 1.45, edge, spine, 185)
        trim("Cape fine", lambda v: cape(v, 0.915), 0.56, edge, spine, 186)
    return obj


def cowl(hexcode):
    m = cloth(hexcode)
    for y0, r in [(0, 7.6), (6, 6.15)]:
        trim(
            "Scarf",
            lambda a: tailored(
                a, y0 - 11 - 5 * np.cos(a) + 2.2 * np.sin(a * 3 + 0.2) + 1.5 * np.sin(a * 2 + y0), 5.5
            ),
            r,
            m,
            spine,
        )


def moon(p, r, ma, par):
    t = np.linspace(-1, 1, 74)[:, None]
    k = np.linspace(-pi, pi, 32, endpoint=False)[None, :]
    a = t * 2.27
    w = 0.04 + (0.46 * r) * np.cos(t * 0.5 * pi) ** 1.08
    b = 0.67 * r + w * 0.21 + w * 0.85 * np.cos(k)
    x = -b * np.cos(a)
    y = b * np.sin(a)
    q = p + vec(x * 0.84 + y * 0.54, -x * 0.54 + y * 0.84, w * 0.69 * np.sin(k))
    geo("Moon", q, grid(q, True, True), ma, par)


def wing(s, pts, rs, width, material, bone, cols, veil=False):
    # A petal, following a curved spine and tapering naturally to its tip.
    x = np.linspace(0, 1, 84)[:, None]
    v = np.linspace(-pi, pi, 64, endpoint=False)[None, :]

    def at(x, v):
        ps = np.linspace(0, 1, len(rs))
        cr = CubicSpline(ps, np.array(pts), bc_type="natural")
        c = cr(x)
        d = unit(cr(x, nu=1))
        w = unit(np.cross([0, 0, 1], d))
        n = unit(np.cross(d, w))
        r = PchipInterpolator(ps, rs)(x)
        u = np.cos(v)
        ridge = np.cos(5.7 * u + 1.15 * x) * r * 0.041 if veil else 0.0
        q = c + w * (r * u)[..., None] + n * (r * width * np.sin(v) + ridge)[..., None]
        return q * [s, 1, 1]

    q = at(x, v)
    obj = geo("Sail", q, grid(q, True, s < 0), material, bone)
    dye = mix(tint(cols[0]), tint(cols[1]), step(0.12, 0.92, x) + np.cos(v) * 0)
    dye = mix(dye, tint(cols[2]), step(0.85, 0.997, abs(np.cos(v))) * 0.85 + step(0.86, 1, x) * 0.12)
    if veil:
        band = abs(0.73 + 0.115 * np.cos(np.cos(v) * 4) - x)
        dye = mix(dye, tint("ffc786"), step(0.019, 0.005, band))
        for j in [-2, -1, 0, 1, 2]:
            d = np.hypot((np.cos(v) - j * 0.36) / 0.064, (x - (0.82 - j * j * 0.03)) / 0.022)
            dye = mix(dye, tint("ffe2a0"), step(1, 0.45, d))
    paint(obj, dye)
    return at


if look == 2:
    piece = 2
    # Indigo velvet moon moth
    q = hat(
        [
            (72, 0, 0, 53, 47),
            (76, 0, 0, 59, 53),
            (92, 0, 0, 59, 52),
            (106, -1, 0, 53, 46),
            (118, -3, 0, 43, 39),
            (126, -6, 0, 29, 22),
            (131, -7, 0, 0.05, 0.05),
        ],
        ink,
        20,
        -0.045,
    )
    geo("Cap", q, grid(q), ink, head)

    def brim(a):
        return vec(55 * np.sin(a), 74.0 - 19 * np.sin(a) ** 2 - 3 * np.sin(a) - 4 * np.cos(4 * a), 49 * np.cos(a))

    trim("Brim", brim, 5.35, midnight, head, 166)
    trim("Brim edge", lambda a: brim(a) * [1.086, 1, 1.093], 0.97, gild, head, 166)
    moon(np.array([2, 88, 53]), 12.5, gild, head)
    for s in [-1, 1]:
        for x, y, r in [
            (16, 87, 2.65),
            (26, 99, 3.5),
            (40, 80, 2.2),
            (13, 110, 1.17),
            (34, 89, 1.3),
            (40, 92, 1.21),
            (23, 82, 1.05),
        ]:
            facet([s * x, y, 53 * np.sqrt(max(0.07, 1 - (x / 59) ** 2)) - max(0, (y - 92) * 0.39)], r, pearl)
        j = int(s > 0)
        wing(
            s,
            [(14, 104, -2), (25, 126, -8), (46, 142, -6), (70, 145, -1), (86, 137, 5)],
            [1, 7.5, 12, 8.8, 0.25],
            0.61,
            midnight,
            ears[j],
            ["31264d", "7e62ab", "f6b678"],
            True,
        )
        piece = 22
        wing(
            s,
            [(26, -17, -18), (69, 8, -37), (95, 53, -47), (119, 79, -43), (123, 92, -35)],
            [4, 30, 27, 12, 0.16],
            0.31,
            midnight,
            ears[j],
            ["35254f", "654296", "efa36e"],
            True,
        )
        wing(
            s,
            [(38, -15, -23), (72, -32, -27), (97, -57, -19), (111, -59, 1)],
            [0.3, 23, 18, 0.18],
            0.45,
            midnight,
            ears[j],
            ["271c47", "565198", "fdc38a"],
            True,
        )
        piece = 2
        pipe("Drop chain", [(s * 57, 59, 14), (s * 63, 46, 17), (s * 65, 36, 17)], 0.64, gild, head, 10, 23)
        facet([65 * s, 30, 17], 6.5, gild, head)
        for h in [44, 57]:
            ball("Seed pearl", (s * (65 - (h - 36) * 0.36), h, 17), (1.7, 1.7, 1.7), pearl, head)
    piece = 11
    cowl("493471")
    bodycape(ink, gild, length=38, ruffle=9, offset=0)
    for a in np.linspace(-pi, pi, 16, endpoint=False):
        facet(skirt(a, 0.59, 38, 9, 0) + [1.15 * sin(a), 0, 1.15 * cos(a)], 3.35, pearl, spine).name = "Cape star"
    facet([0, -23, 64], 14, gild, spine)
    squash("Opal", [0, -23, 67], [3.1, 4.7, 1.78], swatch("80cdf7"), spine)

if look == 3:
    piece = 3
    # Cinema popcorn, fluffy tips with a caramel gradient and red paper concertina frill
    red = cloth("c9253c")
    butter = cloth("ffdf8c")
    for i in range(13):
        a = i * 2 * pi / 13.0
        c = np.array([50 * np.sin(a), 96 + 3 * np.cos(a * 5) - 13 * np.sin(a) ** 2, 44 * np.cos(a)])
        for r, p in [(18, c), (12, c + [9 * cos(a), 11, -8 * sin(a)]), (12.8, c + [-7 * cos(a), 8, 6 * sin(a)])]:
            q = oval(p, np.array([r * 1.11, r, r]) * rng.uniform(0.87, 1.17, (3,)), 26, 34)
            q += unit(q - c) * 0.86 * np.sin(q * 0.41 + 1.75)
            dye = mix(tint("ffac38"), tint("fff5c6"), step(-r * 0.76, r * 0.54, q[:, :, 1] - p[1]))
            paint(geo("Kernel", q, grid(q), butter, head), dye)
    for h, w, n in [(116, 31, 7), (124, 10, 3)]:
        for a in np.arange(n) * 2 * pi / n:
            c = np.array([w * sin(a), h + rng.uniform(-2, 5), w * cos(a)])
            for r, p in [(21, c), (13, c + [9, 12, -7]), (11, c + [-11, 11, 4])]:
                q = oval(p, [r * 1.03, r * 0.94, r], 26, 32)
                q += unit(q - c) * 0.86 * np.sin(q * 0.42 + 0.35)
                paint(
                    geo("Corn", q, grid(q), butter, head),
                    mix(tint("ffad3d"), tint("fff7c8"), step(-r * 0.96, r * 0.52, q[:, :, 1] - p[1])),
                )
    # Bias-cut band, piped at both edges
    a = np.linspace(-pi, pi, 144, endpoint=False)[None, :]
    v = np.linspace(0, 1, 18)[:, None]

    def circ(a, t):
        return vec(
            (59 + 5 * t) * np.sin(a), 72 + 14 * t - 17 * np.sin(a) ** 2 - 5 * np.sin(a), (54 + 4 * t) * np.cos(a)
        )

    q = circ(a, v)
    paint(
        geo("Cap", q, grid(q), red, head),
        mix(tint("e32535"), tint("fff5da"), step(-0.1, 0.1, np.sin(a * 12 + v * 1.2))),
    )
    for h in [0, 1]:
        trim("Lip", lambda a: circ(a, h), 1.83, red)
    crown_badge(vec(34, 73, 51), 15, gild, head)
    piece = 12
    q = skirt(a, v, 38, 8, -1)
    q[:, :, 2] += np.sin(a * 20) * 2 * v * np.cos(a)
    q[:, :, 0] += np.sin(a * 20) * 2 * v * np.sin(a)
    paint(
        geo("Cape fan", q, grid(q, True, True), red, spine),
        mix(tint("e0333a"), tint("fff8da"), step(-0.16, 0.16, np.sin(a * 14 + v * 0.6))),
    )
    trim("Cape hem", lambda x: skirt(x, 1, 38, 8, -1), 2.2, gild, spine, 164)
    cowl("b0182e")
    for s in [-1, 1]:
        squash("Velvet bow", (s * 14, -19, 63), (13, 10, 6), red, spine, -s * 12)
    crown_badge(vec(0, -18, 71), 11, gild, spine)

if look == 4:
    piece = 4
    # Lantern jelly. Opaline radial flutes fade from lavender into seafoam.
    aqua = cloth("56bccc")
    q = hat(
        [
            (67, 0, 0, 51, 46),
            (69, 0, 0, 69, 62),
            (77, 0, 0, 82, 69),
            (91, 0, 0, 82, 71),
            (114, 0, 0, 73, 65),
            (132, 0, 0, 55, 48),
            (143, 0, 0, 30, 26),
            (146, 0, 0, 0.09, 0.09),
        ],
        aqua,
        4,
        0.028,
    )
    a = np.linspace(-pi, pi, q.shape[1], endpoint=False)[None, :]
    x, y, z = q.transpose(2, 0, 1)
    pleat = (np.cos(a * 12) * 3.0 + 0.8 * np.cos(a * 24)) * step(141, 74, y)
    x += pleat * np.sin(a)
    z += pleat * np.cos(a)
    y += np.cos(a * 12) * 4.3 * step(103, 65, y)
    dye = mix(tint("7861d3"), tint("58d3df"), step(73, 132, y))
    dye = mix(dye, tint("effef2"), step(125, 149, y) * 0.83 + step(85, 66, y) * 0.66)
    dye = mix(dye, tint("fff7e9"), step(0.96, 0.999, np.cos(a * 12)) * 0.31 * step(145, 137, y))
    for i in range(24):
        h = 87 + 9 * (i % 2) + 4 * sin(i * 7)
        r = 2.2 if i % 2 else 4
        dye = mix(
            dye, tint("fff3be"), step(1.45, 0.45, np.hypot((y - h) / r, np.sin((a - i * pi / 12) * 0.5) * 155 / r))
        )
    paint(geo("Bell", q, grid(q), aqua, head), dye)
    for s in [-1, 1]:
        for j in range(3):
            t = np.linspace(0, 1, 72)
            a = s * (1.10 + j * 0.52)
            h = 87 + j * 14 + 18 * (s < 0)
            ribbon = vec(
                (73 + 11 * t) * np.sin(a) + 6 * np.sin(t * 8 + j),
                72 - h * t,
                62 * np.cos(a) + 8 * np.sin(t * 7) + t * 5,
            )
            bone = ears[int(s > 0)]
            pipe("Ribbon", ribbon, 1.56 if j == 0 else 1.04, pearl, bone, 12, 74)
            squash("Sea glass", ribbon[-1], (4.2, 7.3, 4.2), swatch("69d7ea"), bone)
            for i in [13, 35, 62]:
                ball("Pearl", ribbon[i], [2.37] * 3, pearl, bone)
    piece = 13
    cowl("398eb5")
    q = skirt(np.linspace(-pi, pi, 168, endpoint=False)[None, :], np.linspace(0, 1, 44)[:, None], 35, 10, -2)
    paint(
        geo("Cape", q, grid(q, True, True), aqua, spine),
        mix(tint("68cddd"), tint("4032ae"), step(-58, -20, q[:, :, 1])),
    )
    trim("Cape pearls", lambda v: skirt(v, 1, 35, 10, -2), 1.35, pearl, spine, 168)
    facet([0, -18, 67], 12, gild, spine)

if look == 5:
    piece = 5
    # Black cat hood and a Highland tartan, finished with a bell and brass studs.
    soot = cloth("292539")
    q = hat(
        [
            (71, 0, 0, 46, 42),
            (75, 0, 0, 60, 53),
            (89, 0, 0, 60, 52),
            (106, 0, -2, 52, 46),
            (118, 0, -1, 41, 35),
            (126, 0, 0, 24, 20),
            (130, 0, 0, 0.01, 0.01),
        ],
        soot,
        19,
        0.025,
    )
    geo("Cap", q, grid(q), soot, head)
    trim(
        "Edge",
        lambda a: vec(56 * np.sin(a), 76 - 19 * np.sin(a) ** 2 + 2 * np.sin(a), 49 * np.cos(a)),
        5.2,
        soot,
        head,
    )
    for j, s in enumerate([-1, 1]):
        q = loft(
            [
                (92, 37, 2, 16, 10),
                (105, 40, 2, 24, 17),
                (119, 47, 0, 20, 15),
                (139, 58, -3, 11, 8),
                (149, 62, -3, 5, 4),
                (151, 62, -3, 0.08, 0.08),
            ],
            58,
            76,
        )
        x, y, z = q.transpose(2, 0, 1)
        x *= s
        dye = mix(
            tint("292539"),
            tint("f58076"),
            step(0.55, 0.85, z / (1 + np.max(z, axis=1, keepdims=True))) * step(110, 117, y) * step(147, 141, y),
        )
        paint(geo("Ear", q, grid(q, True, s < 0), soot, ears[j]), dye)
    for h in [121, 130]:
        arch("Ring", vec(66, h, 0), 1.2, gild, ears[1], vec(6, -1.4, 0), vec(0, 0, 9))
    for x in [-14, 0, 14]:
        facet([x, 85 + 6 * (x == 0), 52 - x * x * 0.007], 7 if x == 0 else 3.6, gild)
    piece = 14
    a = np.linspace(-pi, pi, 200, endpoint=False)[None, :]
    v = np.linspace(0, 1, 60)[:, None]
    q = skirt(a, v, 32, 5, 0)
    u = a * 10 + 0.31 * v
    w = v * 8.6 - 0.9 * np.sin(a * 2)
    dye = mix(
        tint("d62c3d"), tint("40172b"), 0.44 * step(0.2, -0.2, np.cos(u)) + 0.52 * step(0.2, -0.2, np.sin(w))
    )
    dye = mix(
        dye,
        tint("ffe0a5"),
        0.75 * np.maximum(step(0.12, 0.06, abs(np.cos(u + 0.5))), step(0.13, 0.04, abs(np.sin(w - 0.6)))),
    )
    paint(geo("Cape", q, grid(q, True, True), rose, spine), dye)
    trim("Cape hem", lambda x: skirt(x, 1, 32, 5, 0), 1.34, ink, spine, 168)
    cowl("b62738")
    squash("Bell", (0, -26, 66), (11, 11, 10), gild, spine)
    squash("Hole", (0, -28, 75), (2.7, 2.7, 1.4), plum, spine)
    pipe("Hole line", [(0, -28, 75), (0, -32, 74), (0, -36, 69)], 0.72, plum, spine)
    arch("Ring", vec(0, -15, 66), 1.56, gild, spine, vec(4, 0, 0), vec(0, 5, 0))
if look == 7:
    piece = 7
    # Aviator, leather ear protectors and a racing stripe over the helmet.
    leather = cloth("81442f")
    q = hat(
        [
            (65, 0, 0, 44, 42),
            (70, 0, 0, 60, 54),
            (91, 0, 0, 57, 52),
            (113, 0, 0, 45, 39),
            (125, 0, 0, 26, 23),
            (130, 0, 0, 0.1, 0.1),
        ],
        leather,
        13,
    )
    x, y, z = q.transpose(2, 0, 1)
    dye = mix(tint("f68c33"), tint("fff0ce"), step(11, 9, abs(x)) + 0.99 * step(1.6, 0.6, abs(abs(x) - 15)))
    paint(geo("Cap", q, grid(q), leather, head), dye)
    trim("Edge", lambda a: vec(56 * np.sin(a), 68 - 13 * np.sin(a) ** 2, 50 * np.cos(a)), 4, leather, head)
    for j, s in enumerate([-1, 1]):
        p = vec(s * 24, 91, 51)
        u = vec(20, 0, -s * 7)
        v = vec(0, 17, -6)
        arch("Rim", p, 5, leather, head, u, v)
        arch("Rim", p + [0, 1, 3.1], 2.4, gold, head, u * 0.98, v * 0.98)
        squash("Lens", p, (21, 16, 9), swatch("27566a", 0.2, 0.24, 0.28), head)
        pipe("Glint", [p + [-10, 5, 7], p + [-5, 9, 6.8], p + [3, 10.5, 6]], [0.36, 1.52, 0.42], softWhite, head)
        pipe(
            "Strap",
            [(s * 41, 88, 41), (s * 57, 77, 18), (s * 57, 75, -18), (s * 42, 77, -39), (s * 0.12, 77, -54)],
            5.1,
            leather,
            head,
        )
        squash("Cup", (s * 57, 56, 0), (14, 24, 22), leather, head)
        squash("Shell", (s * 65, 56, 0), (10, 17, 16), gold, head)
        for i in range(3):
            wing(
                s,
                [
                    (67, 60 - i * 7, 1),
                    (84 - 4 * i, 63 - i * 10, -4),
                    (101 - 6 * i, 82 - 15 * i, -14),
                    (104 - 6 * i, 89 - i * 16, -18),
                ],
                [2, 7.5, 4, 0.1],
                0.7,
                pearl,
                ears[j],
                ["ffa82d", "fff7c8", "ffdf94"],
            )
    pipe("Bridge", [(-7, 91, 58), (0, 92, 59), (7, 91, 58)], 3.6, gold, head)
    piece = 15
    cowl("188e90")
    piece = 23
    for i in range(2):
        wing(
            1,
            [
                (0, -12, -49),
                (45, -27 - i * 12, -57),
                (93 - i * 24, -17 - i * 25, -53),
                (115 - i * 22, -30 - i * 29, -37),
            ],
            [7, 12, 10, 0.2],
            0.23,
            ink,
            tail,
            ["124855", "169b99", "80ddb4"],
            True,
        )
    piece = 15
    crown_badge(vec(-28, -16, 62.5), 11, gild, spine)
if look == 8:
    piece = 8
    # Magician, an asymmetric crumpled felt hat, an embroidered cape and a long tassel.
    felt = cloth("462d5e")
    q = loft(
        [
            (72, 0, 0, 50, 47),
            (74, 0, 0, 106, 90),
            (80, 0, 0, 106, 89),
            (84, 0, 0, 61, 55),
            (97, -3, 0, 56, 51),
            (106, -7, -1, 54, 46),
            (120, -11, -1, 45, 38),
            (127, -7, 0, 36, 32),
            (139, 2, 1, 33, 26),
            (154, 17, 3, 25, 17),
            (161, 29, 6, 14, 10),
            (164, 34, 6, 0.16, 0.16),
        ],
        118,
        204,
    )

    def rumple(q):
        x, y, z = q.transpose(2, 0, 1)
        d = np.hypot(x, z)
        y += (-0.089 * x + (0.08 * x - 0.036 * z + np.sin(x * 0.057 + z * 0.026) * 12) * step(50, 105, d)) * step(
            161, 82, y
        )
        return q

    q = rumple(q)
    x, y, z = q.transpose(2, 0, 1)
    dye = mix(tint("382148"), tint("864a94"), step(75, 162, y))
    dye = mix(dye, tint("ebae5b"), step(97, 102, np.hypot(x, z * 1.18)))
    paint(geo("Cap", q, grid(q), felt, head), dye)
    wing(
        1,
        [(13, 142, 2), (44, 145, 4), (65, 132, 8), (72, 115, 11)],
        [18, 14, 9, 0.32],
        0.85,
        felt,
        head,
        ["713f89", "804796", "efa055"],
    )
    pipe("Tassel", [(72, 118, 12), (74, 108, 16), (75, 99, 19)], 0.92, gild, head)
    crown_badge(vec(75, 95, 19), 7, gild, head)
    for h, r in [(88, 2), (103, 2), (98, 5), (93, 5)]:
        trim(
            "Ribbon",
            lambda a: vec(
                (60 - (h - 88) * 0.32) * np.sin(a) - (h - 84) * 0.28,
                h - 5 * np.sin(a),
                (55 - (h - 88) * 0.23) * np.cos(a),
            ),
            r,
            gild if r == 2 else rose,
        )
    for x, y, r in [
        (0, 120, 5),
        (-29, 112, 3),
        (15, 135, 3),
        (-11, 143, 2.5),
        (-4, 109, 2.6),
        (-16, 125, 1.5),
        (21, 116, 2.5),
    ]:
        facet([x, y, np.max(q[:, :, 2] - np.hypot(q[:, :, 0] - x, q[:, :, 1] - y)) + 1.3], r, pearl)
    moon(np.array([-20, 96, 60]), 13, gild, head)
    piece = 16
    bodycape(felt, gild, length=46, ruffle=7)
    cowl("752749")
    for a in np.linspace(-pi, pi, 16, endpoint=False):
        crown_badge(skirt(a, 0.62, 46, 7, 0) + [1.5 * sin(a), 0, 1.5 * cos(a)], 4, gild, spine)
    facet([0, -23, 65], 13, gild, spine)
    squash("Garnet", [0, -23, 68], [4.5, 5.1, 3], swatch("f34e60"), spine)


# Sculpt the fabric around the moving ghost instead of a rigid cylinder.
def jacket(material, width, hues):
    a = np.linspace(-pi, pi, 224, endpoint=False)[None, :]
    t = np.linspace(0, 1, 66)[:, None]

    def at(a, t, d=0):
        y = -7 - 8 * np.cos(a) - (width + 3.8 * np.cos(2 * a) + 2 * np.sin(a)) * t + 5 * np.sin(a) ** 2
        radius = 4.8 + 4 * t + 3.4 * np.sin(a) ** 6 * np.cos(t * pi * 0.85) + 0.9 * np.sin(4 * pi * t + 3 * a) + d
        return tailored(a, y, radius)

    q = at(a, t)
    paint(geo("Cape jacket", q, grid(q, True, True), material, spine), hues(a, t))
    trim("Cape seam", lambda a: at(a, 1), 1.75, material, spine, 228)
    return at


def panel(name, path, ma, par=spine, flip=False):
    u = np.linspace(0, 1, 36)[None, :]
    v = np.linspace(0, 1, 54)[:, None]
    q = path(u, v)
    return geo(name, q, grid(q, False, flip), ma, par)


if look == 9:
    piece = 9
    # Racer. Black moto jacket with asymmetrical snap-down lapels and a silk band.
    onyx = swatch("191924", 0.47, 0.08)
    leather = swatch("302f3d", 0.4, 0.09)
    scarlet = swatch("dd1830", 0.44)
    alloy = swatch("c8d1d6", 0.32, 0.02, 0.55)

    def bike(x, t):
        a = np.abs(x)
        col = mix(tint("171724"), tint("343443"), step(0.64, 0.82, a) + 0 * t)
        col = mix(
            col, tint("ce1025"), step(0.46, 0.67, a) * step(0.061, 0.02, abs(t - 0.32 + 0.125 * np.cos(2 * x)))
        )
        col = mix(
            col, tint("faf1e5"), step(0.6, 0.76, a) * step(0.037, 0.015, abs(t - 0.46 + 0.14 * np.cos(2 * x)))
        )
        col = mix(col, tint("12141e"), step(0.86, 0.94, t))
        return col

    piece = 17
    jacketAt = jacket(onyx, 47, bike)
    for s in [-1, 1]:

        def lapel(u, v):
            a = s * (0.04 + 0.77 * (1 - v) + u * (0.19 + 0.31 * np.sin(v * pi)))
            return jacketAt(a, 0.60 * v + 0.07 * u + 0.10 * np.sin(v * pi), 3.5 + 1.6 * np.sin(u * pi))

        panel("Cape lapel", lapel, leather, spine, s > 0)
        pipe("Cape piping", lapel(np.array([0.98]), np.linspace(0.03, 0.98, 30)), 0.8, alloy, spine)
        for u, v in [(0.8, 0.22), (0.75, 0.74)]:
            ball("Cape rivet", lapel(u, v) + [s * 0.7, 0, 1.1], [1.65] * 3, alloy, spine)
        for i in range(4):
            pos = jacketAt(s * (1.3 + i * 0.22), 0.12, 1.2)
            ball("Cape stud", pos, [1.95] * 3, alloy, spine)
        flap = lambda u, v: jacketAt(s * (0.36 + u * 0.47), 0.8 - u * 0.14, 1.1)
        pipe("Cape zipper", flap(np.linspace(0, 1, 16), 0), 0.88, alloy, spine)
        squash("Cape tab", flap(0.07, 0) + [0, -2, 1.7], [1.55, 3, 0.8], alloy, spine, -18 * s)
    pipe(
        "Cape zip", [jacketAt((0.83 - i) * 0.28, i, 1.1) for i in np.linspace(0.25, 0.98, 22)], 1.37, alloy, spine
    )
    for a in [0.24, 0.31, 0.38, 0.45, 0.52, 0.59, 0.66, 0.73, 0.8, 0.87, 0.94]:
        ball("Cape tooth", jacketAt((0.83 - a) * 0.28, a, 2.45), [2, 0.53, 0.49], onyx, spine)
    for a0 in [-0.06, 0.02]:
        trim(
            "Scarf",
            lambda x: tailored(x, -7 - 7 * np.cos(x) + 2.6 * np.sin(x * 3 + 10 * a0) + 46 * a0, 5),
            4.1,
            scarlet,
            spine,
        )
    arch("Chain", vec(0, -21, 62), 1.41, alloy, spine, vec(5, 0, 0), vec(0, 5, 0))
    piece = 19
    # Slim swept lenses, folded along the brow and wrapping toward the temples.
    for s in [-1, 1]:

        def lens(u, v):
            x = 5 + 49 * u
            y = 56 + 6 * u - 0.35 * np.cos(5 * u) - v * (19 + 6 * np.sin(u * pi) - 12 * u**6)
            z = 58 - 29 * u**2 - v * 1.7
            return vec(s * x, y, z)

        u = np.linspace(0, 1, 30)
        obj = panel("Visor", lens, onyx, head, s > 0)
        a = np.linspace(0, 1, 36)[None, :]
        b = np.linspace(0, 1, 54)[:, None]
        shade = mix(tint("211834"), tint("13121d"), step(0.08, 0.82, b) + a * 0)
        shade = mix(shade, tint("c73447"), step(0.65, 1, b) * 0.71)
        shade = mix(
            shade,
            tint("f6a79e"),
            step(0.06, 0.026, abs(a - 0.26 + 0.33 * b)) * 0.51
            + step(0.021, 0.011, abs(a - 0.36 + 0.33 * b)) * 0.34,
        )
        paint(obj, shade)
        for h in [0.0, 1.0]:
            pipe("Rim", lens(u, h), 1.58, onyx, head)
            pipe("Rim", lens(h, u), 1.58, onyx, head)
        pipe("Temple", [lens(1, 0.12), [s * 57, 59, 14], [s * 54, 52, -10]], 2.59, onyx, head)
        for x in [0.81, 0.91]:
            ball("Stud", lens(x, 0.02) + [0, 0, 1.7], [1.04] * 3, alloy, head)
    pipe("Bridge", [(-7, 50, 58), (0, 51, 58), (7, 50, 58)], 2.64, onyx, head)
    piece = 9
    # Crimson headband, the knot and two tapered tails are visible from behind.
    a = np.linspace(-pi, pi, 178, endpoint=False)[None, :]
    v = np.linspace(0, 1, 45)[:, None]

    def band(a, v):
        y = 73 + 18 * v - 6 * np.sin(a) ** 2 + 6 * np.sin(a) + 1.6 * np.sin(3 * a + v * 2)
        q = tailored(a, y, 4 + 0.67 * np.sin(v * 9 + a))
        return q

    q = band(a, v)
    dye = mix(tint("b90b25"), tint("fc2c42"), 0.5 + 0.44 * np.sin(a * 3 + v * 9))
    dye = mix(dye, tint("ffbea1"), 0.79 * step(0.05, 0.018, np.abs(v - 0.19)))
    paint(geo("Band", q, grid(q), scarlet, head), dye)
    for t0 in [0, 1]:
        trim("Binding", lambda a: band(a, t0), 1.5, scarlet, head)
    squash("Knot", (-46, 67, -28), (14, 12, 13), scarlet, head)
    for i in range(2):
        wing(
            -1,
            [
                (41, 69, -25),
                (69, 72 - i * 10, -39),
                (92 - i * 11, 97 - 39 * i, -36),
                (110 - i * 12, 103 - 39 * i, -27),
            ],
            [6, 11, 10, 0.12],
            0.28,
            scarlet,
            ears[0],
            ["8f0b17", "ff2b3c", "c51d2b"],
        )

if look == 10:
    piece = 10
    # Stratospheric pilot. Raised polarized visor, swept carbon fins, segmented yoke.
    titanium = swatch("cddde8", 0.31, 0.03, 0.55)
    chalk = swatch("ecf6ff", 0.36)
    carbon = swatch("121c37", 0.41)
    indigo = swatch("183494", 0.39, 0.07, 0.26)
    neon = swatch("4eebff", 0.21, 0.1, 0.13)
    q = hat(
        [
            (64, 0, 0, 53, 46),
            (68, 0, 0, 63, 56),
            (88, 0, -1, 64, 59),
            (112, 0, -4, 57, 51),
            (129, 0, -5, 40, 36),
            (136, 0, -5, 20, 18),
            (138, 0, -5, 0.1, 0.1),
        ],
        chalk,
        23,
    )
    x, y, z = q.transpose(2, 0, 1)
    y -= step(92, 59, y) * step(3, -25, z) * 28.0
    z -= step(97, 54, y) * step(3, -25, z) * 2.5
    dye = mix(tint("e9f0ff"), tint("1b47b6"), step(11, 9, abs(x)) + 0.96 * step(2.7, 1.8, abs(abs(x) - 18)))
    dye = mix(dye, tint("101c38"), step(87, 78, y))
    paint(geo("Helm", q, grid(q), chalk, head), dye)

    def glass(u, v):
        a = u * 2.86 - 1.43
        x = (67 - 8 * v) * np.sin(a)
        y = 72 + 33 * v - (21 - 18 * v) * np.sin(a) ** 2 - 4 * np.cos(a * 4)
        z = (66 - 6 * v) * np.cos(a) - 1
        return vec(x, y, z)

    q = glass(np.linspace(0, 1, 138)[None, :], np.linspace(0, 1, 48)[:, None])
    x, y, z = q.transpose(2, 0, 1)
    dye = mix(tint("173a85"), tint("0a1336"), step(69, 101, y))
    dye = mix(dye, tint("23d1f9"), step(87, 61, y) * 0.52)
    dye = mix(dye, tint("629ace"), step(33, 35, x + y * 0.81 - 13) * step(52, 48, x + y * 0.81 - 13) * 0.41)
    paint(geo("Visor", q, grid(q, False), carbon, head), dye)
    for i in [0, 1]:
        path = glass(np.linspace(0, 1, 92), i)
        pipe("Lens rim", path, 2.9, carbon, head, 16, 106)
        pipe(
            "Laser", path * [1.041, 1, 1.05], 1.1 if i == 0 else 0.56, neon if i == 0 else titanium, head, 12, 106
        )
    for j, s in enumerate([-1, 1]):
        for i, (x, w, r, m) in enumerate(
            [
                (58, 14, 27, carbon),
                (68, 9, 23, titanium),
                (73, 6, 19, indigo),
                (77, 5, 15, neon),
                (79, 5, 12, carbon),
            ]
        ):
            squash("Transducer", (s * x, 47, -1), (w, r, r), m, head)
        for y in [42, 47, 52]:
            pipe("Slits", [(s * 83, y, -6), (s * 84, y, 0), (s * 83, y, 6)], 0.85, neon, head)
        for i in range(2):
            wing(
                s,
                [
                    (69, 56 - 12 * i, -7),
                    (82, 66 - 21 * i, -24),
                    (96 - i * 3, 96 - 27 * i, -38),
                    (107 - 9 * i, 117 - 33 * i, -57),
                ],
                [4, 11 - 3 * i, 7 - 3 * i, 0.09],
                0.43,
                indigo,
                ears[j],
                ["142253", "2366da", "66f2ff"] if i == 0 else ["9faac8", "e3f0ff", "fbffff"],
            )
        pipe(
            "Helmet rim",
            [(s * 61, 68, 14), (s * 54, 27, 11), (s * 44, 1, 28), (s * 39, -4, 35)],
            4.0,
            titanium,
            head,
        )
        pipe(
            "Helmet join",
            [(s * 61, 70, -14), (s * 48, 53, -34), (s * 32, 49, -46), (-s * 0.6, 46, -55)],
            6.0,
            carbon,
            head,
        )
    pipe("Mic", [(-69, 38, 9), (-65, 26, 32), (-48, 17, 53), (-30, 14, 57)], 1.3, carbon, head)
    squash("Mouthpiece", (-30, 14, 58), (8, 3.85, 4), carbon, head, -12)

    for h0 in [0, 6, 12]:
        pipe("Vent", [(-16, 51 + h0, -56), (0, 51 + h0, -58), (16, 51 + h0, -56)], 2.1, carbon, head)

    def flight(a, t):
        d = np.abs(a)
        m = mix(tint("e4f4fc"), tint("254ec1"), step(0.32, 0.37, d) + 0 * t)
        m = mix(m, tint("0d1e3f"), step(0.12, 0.07, abs(t - 0.66 + 0.24 * np.sin(d * 2))))
        m = mix(m, tint("3cd8f3"), step(0.042, 0.016, abs(t - 0.66 + 0.24 * np.sin(d * 2))))
        return mix(m, tint("101b36"), step(0.8, 0.89, t))

    piece = 18
    jacket(carbon, 39, flight)
    for w, y, r, m in [(5, -7, 7, carbon), (10, -10, 5, titanium), (14, -10, 1.75, neon)]:
        trim("Scarf ring", lambda a: tailored(a, y - 9 * np.cos(a), w), r, m, spine, 162)
    for j, co in enumerate([carbon, neon, indigo]):
        t = 1 - 0.25 * j
        squash("Cape Reactor", (0, -32, 65 + j * 2), (11 * t, 11 * t, 4), co, spine)

if look == 20:
    piece = 20
    for s in [-1, 1]:
        arch("Frames", vec(s * 24, 47, 53), 1.34, gold, head, vec(20.4, 0, -s * 5.7), vec(0, 20, -0.5))
        pipe("Temple", [(s * 44, 48, 47), (s * 54, 49, 30), (s * 56, 48, 0)], 1.09, gold, head)
    pipe("Bridge", [(-5, 49, 58), (0, 52, 58.2), (5, 49, 58)], 1.25, gold, head)
if look == 21:
    # Cut-glass, cobalt racing shades with a continuous swept bridge.
    piece = 21
    cyan = swatch("65f4ff", 0.25, 0.12, 0.17)

    def polar(u, v):
        a = (u * 2 - 1) * 1.17
        return vec(
            64 * np.sin(a),
            57 + 4 * np.sin(a) ** 2 - v * (18 + 5 * np.sin(a * pi) ** 2 - 5 * np.cos(a * 5)),
            59 * np.cos(a) + 2 - 3 * v,
        )

    u = np.linspace(0, 1, 120)[None, :]
    v = np.linspace(0, 1, 38)[:, None]
    q = polar(u, v)
    obj = geo("Visor", q, grid(q, False, True), ink, head)
    dye = mix(tint("0a183e"), tint("174b93"), step(0, 0.97, v) + 0 * u)
    dye = mix(dye, tint("25b8df"), 0.72 * step(0.72, 1, v) + 0.33 * step(0.06, 0.047, abs(u + v * 0.094 - 0.28)))
    paint(obj, dye)
    for x in [0.0, 1.0]:
        pipe("Rim", polar(x, np.linspace(0, 1, 24)), 1.2, cyan, head)
        pipe("Rim", polar(u[0], x), 1.2, cyan, head, 14, 93)
        s = x * 2 - 1
        pipe("Temple", [polar(x, 0.25), [s * 58, 51, 12], [s * 53, 48, -10]], 2.6, midnight, head)
if look == 24:
    piece = 24
    for j, s in enumerate([-1, 1]):
        for i in range(4):
            wing(
                s,
                [
                    (26, -30, -46),
                    (64, -13 - i * 6, -59),
                    (96 - i * 4, 8 - i * 12, -52),
                    (119 - i * 8, 42 - i * 21, -41),
                ],
                [3, 13 - i, 11 - i, 0.12],
                0.53,
                pearl,
                ears[j],
                ["e3b27d", "fff7dd", "fffef7"],
            )
        crown_badge([s * 42, -20, -63], 8, gild, ears[j])

scene = C.scene
scene.render.fps = 24
scene.frame_start = 1
scene.frame_end = 144


def smooth(a, b, t):
    q = min(1, max(0, (t - a) / (b - a)))
    return q * q * (3 - 2 * q)


def beat(a, b, c, d, t):
    return smooth(a, b, t) * (1 - smooth(c, d, t))


def bump(a, b, c, t):
    return beat(a, b, b, c, t)


channels = {}


def pose(node, angles=(0, 0, 0), offset=(0, 0, 0), size=(1, 1, 1)):
    if node not in channels:
        channels[node] = np.array(node.location)
    node.location = channels[node] + blend(offset)
    node.rotation_euler = np.radians(angles)
    node.scale = size


def mouth_pose(v, yawn=False):
    pose(smile_ctrl, size=(1 - 0.22 * v if yawn else 1 + 0.04 * v, 1, 1 + 0.19 * v))


def eyelids(j, k):
    # Recess each shutter into the skull at rest.
    for lid, sign in [(lids[j], -1), (lower[j], 1)]:
        pose(lid, (sign * 82 * (1 - k), 0, 0), (0, 0, -16 * (1 - k) ** 2.1 - 4.42 * k))
    gaze[j].scale = (1.0, max(0.04, 1.0 - k), max(0.08, 1.0 - k**1.9))
    gaze[j].location = Vector(channels[gaze[j]]) + Vector(blend([0, 0, -7.1 * k * k]))


def performance(f):
    global frame
    frame = f
    t = (frame - 1) / 24
    B = lambda *a: beat(*a, t)
    M = lambda *a: bump(*a, t)
    breath = sin(t * 2 * pi / 3 - 0.6)
    left = B(0.19, 0.26, 0.63, 0.72)
    right = B(0.64, 0.745, 1.12, 1.29)
    notice = B(0.24, 0.65, 0.82, 1.37)
    tilt = B(0.7, 1.15, 1.44, 1.98)
    perk = M(0.27, 0.42, 1.23) + 0.63 * M(0.9, 1.34, 1.7)
    bow = M(1.44, 1.76, 2.07) + 0.48 * M(3.3, 3.68, 4.18)
    reach = B(1.7, 2.22, 3.18, 3.79)
    flex = B(1.79, 2.25, 3.25, 3.78)
    palm = B(1.91, 2.39, 3.26, 3.93)
    bounce = M(1.84, 2.1, 2.45)
    wave = sin(2 * pi * (t - 2.19) * 2.21) * B(2.1, 2.32, 3.13, 3.55)
    follow = sin(2 * pi * (t - 2.25) * 2.21) * B(2.19, 2.4, 3.14, 3.61)
    pride = B(3.54, 4.08, 4.75, 5.71)
    curious = sin(2 * pi * t / 6)
    height = 1.6 * reach + 1.35 * bounce - 5 * bow
    lateral = -3.4 * reach + 1.8 * notice + 1.6 * pride
    height += 5.4 * sin(t * pi * 4 / 6) + 2.9 * (1 - cos(t * pi * 4 / 6))
    lateral += 2.1 * sin(t * pi / 3)
    pose(hips, (0, 0, 1.4 * curious - 3 * reach), (lateral, height, 0))
    pose(
        spine,
        (
            -1.5 + 1.36 * breath + 8 * bow,
            1.8 * curious - 2.8 * reach + 1.4 * pride,
            -4 * notice + 7 * reach - 4 * pride,
        ),
        (0, 0.75 * breath, 0),
        (1 + 0.008 * breath, 1 + 0.012 * breath, 1 + 0.012 * breath),
    )
    pose(
        head,
        (
            1.1 + 2 * breath - 5 * perk + 6 * bow + 2 * flex - 6.5 * pride,
            2.1 * curious - 14 * tilt + 5 * flex + 5 * pride,
            -14 * notice + 14 * tilt - 6 * reach + 5 * pride,
        ),
        (0, 1.3 * breath + 0.75 * perk, 0.9 * bow),
    )
    pose(tail, (6 * sin(4.18 * t) + 5 * bow, 8 * sin(4.18 * t - 0.35) + 11 * reach, 11 * curious + 4 * reach))
    smile = B(1.71, 2.32, 3.19, 3.98) + 0.22 * notice
    mouth_pose(smile)
    pose(jaw, (11.5 * smile + 0.35 * breath, 0, 0), (0, -1 * smile, 0))
    for j, s in enumerate([-1, 1]):
        # Eyes lead each head turn. The second upper lid follows by a fraction.
        dt = t - 0.016 * j
        blink = max([bump(v, v + 0.072, v + 0.21, dt) for v in [0.486, 1.653, 3.578, 5.19]])
        wink = B(4.1, 4.21, 4.43, 4.63) if j == 0 else 0
        shut = max(blink, wink)
        squint = smile * 0.16 + pride * 0.09
        pose(
            gaze[j],
            (
                -3 * perk + 7 * bow + 0.9 * breath,
                0,
                -13 * left + 10 * right + 6 * notice - 8 * tilt + 2.8 * reach + 0.6 * curious,
            ),
        )
        eyelids(j, shut)
        pose(
            brows[j],
            (0, s * (4 * smile - 3 * shut) + 4 * tilt, 0),
            (0, (4.8 if j else 2.3) * perk + 2 * reach - 2 * shut + 1.4 * pride, 0),
        )
        flick = M(0.12 + j * 0.07, 0.22 + j * 0.07, 0.47 + j * 0.07) + M(
            3.8 + 0.1 * j, 3.91 + 0.1 * j, 4.2 + 0.1 * j
        )
        pose(
            ears[j],
            (
                3.5 * breath + 12 * flick - 3 * smile,
                s * (1.5 * breath + 9 * bow - 4 * tilt - 8 * flick),
                -s * 6 * flick,
            ),
        )
        sh, el, wr = arms[j]
        if j == 1:
            pose(
                sh, (-7 + 1.8 * breath - 11 * flex + 5 * bow, -8 - 91 * reach - 4 * bounce - 8 * wave, -5 * reach)
            )
            pose(el, (-4 + 1.1 * breath - 11 * reach, -3 - 41 * flex - 14 * wave, 0))
            pose(wr, (-3 - 5 * palm, -2 - 14 * palm - 20 * follow, 3 - 5 * flex))
        else:
            pose(sh, (-6 + 1.16 * breath - 4 * reach, 6 - 3 * bow, 2 * tilt))
            pose(el, (-7 - 3 * breath - 9 * pride, 3 - 5 * pride, 3))
            pose(wr, (-4 + 3 * bow, -5 + 3 * breath - 6 * pride, 5))
        ripple = sin(2 * pi * t / 3 - 0.65 * s) + 0.24 * sin(4 * pi * t / 3) + s * reach
        crest = reach if j else 0.0
        flutter = follow if j else 0.0
        pose(
            sh,
            (-5 * crest, -s * (14 * crest + 4 * flutter), 1.7 * ripple),
            (
                s * (2 * ripple + 10 * crest - 4 * flutter),
                4 * ripple + 13.6 * crest + 5.8 * wave * j,
                5 * crest + 1.8 * ripple,
            ),
        )


# Animation is solved on the Blender hierarchy in local joint space. Carry
# the complete parent chain into each sampled 3x4 rest-to-posed matrix.
carriers = [
    hips,
    spine,
    head,
    *[v[0] for v in arms],
    *[v[1] for v in arms],
    *[v[2] for v in arms],
    tail,
    tail,
    head,
    *[v[0] for v in legs],
    *[v[1] for v in legs],
    *[v[2] for v in legs],
]
bones = carriers + ears + gaze + brows + lids + lower + [jaw, smile_ctrl]
assert len(bones) == 30


def nod(node, angles=(0, 0, 0), offset=(0, 0, 0)):
    node.rotation_euler = np.array(node.rotation_euler) + np.radians(angles)
    node.location = np.array(node.location) + blend(offset)


def shut_eye(j, k):
    eyelids(j, k)
    nod(brows[j], (0, 0, 0), (0, -1.55 * k, 0))


def flourish(t):
    intent = beat(0.12, 0.43, 0.67, 0.94, t)
    sway = sin(4 * pi * t) * intent
    lift = bump(0.17, 0.46, 0.79, t)
    # Peek up from a dip. The hem swings in the opposite direction.
    nod(hips, (0, 0, 0), (6 * sway, 15 * lift - 6 * bump(0.03, 0.15, 0.29, t), 0))
    nod(head, (-5 * intent, 9 * sway, 0))
    nod(jaw, (-7 * lift, 0, 0), (0, 2 * lift, 0))
    for j, s in enumerate([-1, 1]):
        nod(
            arms[j][0],
            (-8 * intent, -s * (15 * intent + 5 * sway), 0),
            (s * 8 * lift, 7 * lift + s * 6 * sway, 4 * lift),
        )
        nod(legs[j][0], (0, 0, 0), (-6 * sway, -s * 7 * sway - 7 * lift, 0))
    for j, side in enumerate([-1, 1]):
        nod(ears[j], (3 * sway, side * (6 * sway + 3 * lift), 0))
    nod(tail, (0, -12 * sway, 11 * sway))


def clip(t, k):
    performance(1.0)

    if k == 0:
        b = sin(pi * t) ** 2
        delta = sin(2 * pi * t) * b
        nod(spine, (1.8 * b, 1.4 * delta, 1.7 * delta), (0, 1.25 * b, 0))
        nod(head, (2.2 * b, 0.73 * b, 3.9 * delta), (0, 0.73 * b, 0))
        nod(tail, (3 * delta, 6 * delta, 7 * b))
        nod(hips, (0, 0, 0), (0, 8 * b, 0))
        for j in range(2):
            nod(legs[j][0], (0, 0, 0), (0, (j * 2 - 1) * 6 * delta - 3 * b, 0))
        for j in range(2):
            nod(gaze[j], (1.8 * b, 0, 6 * delta))
            nod(ears[j], (4.1 * delta, (-1) ** j * b * 3, 0))
            shut_eye(j, bump(0.62, 0.663, 0.739, t - j * 0.006))
    elif k in (1, 3):
        # Enter and exit the performance by easing local controls. Never blend
        # whole world matrices through a large rotation (the joints would shrink).
        start, end = (1.49, 3.93) if k == 1 else (0, 1.6)
        rest = {o: (np.array(o.location), np.array(o.rotation_euler), np.array(o.scale)) for o in bones}
        performance((start + t * (end - start)) * 24 + 1)
        if k == 3:
            wink = beat(0.47, 0.53, 0.63, 0.77, t)
            shut_eye(0, wink)
            nod(brows[1], (0, 3 * wink, 0), (0, 4 * wink, 0))
            nod(tail, (0, 10 * wink, -9 * wink))
            flourish(t)
        a = beat(0, 0.115, 0.82, 1, t)
        for o, (l, r, z) in rest.items():
            o.location = l + (np.array(o.location) - l) * a
            o.rotation_euler = r + (np.array(o.rotation_euler) - r) * a
            o.scale = z + (np.array(o.scale) - z) * a
    elif k in (2, 6):
        u = np.clip((t - 0.20) / 0.53, 0, 1)
        lift = 4 * u * (1 - u)
        crouch = bump(0, 0.122, 0.20, t) + 0.8 * bump(0.73, 0.813, 1, t)
        nod(hips, (0, 0, 0), (0, 21 * lift - 7 * crouch, 0))
        nod(spine, (11 * crouch - 5 * lift, 0, 0))
        nod(head, (-5 * lift, 2 * lift, 0))
        nod(tail, (-14 * lift, 0, 6 * crouch))
        mouth_pose(lift)
        nod(jaw, (12 * lift, 0, 0))
        for j, s in enumerate([-1, 1]):
            nod(arms[j][0], (8 * crouch, -s * (((12)) * lift), 0))
            nod(arms[j][1], (-7 * crouch, -s * 18 * lift, 0))
            nod(legs[j][0], (-12 * crouch + 13 * lift, 0, 0))
            nod(legs[j][1], (23 * crouch + 18 * lift, 0, 0))
            nod(ears[j], (-18 * lift, -s * 10 * crouch, 0))
            shut_eye(j, max(bump(0.05, 0.12, 0.23, t), bump(0.715, 0.76, 0.87, t)))
    elif k == 4:
        val = t * 2 - 1
        nod(head, (0, 4 * val, 28 * val))
        nod(spine, (0, 0, 11 * val))
        for j in range(2):
            nod(gaze[j], (0, 0, 11 * val))
    elif k == 5:
        for j in range(2):
            shut_eye(j, beat(0.015 + j * 0.038, 0.32, 0.47, 0.99, t))
        nod(head, (1.8 * sin(pi * t), 0, 0))
    elif k == 7:
        curl = 1 - smooth(0.13, 0.61, t)
        stretch = bump(0.29, 0.61, 0.94, t)
        lift = bump(0.44, 0.685, 1, t)
        nod(hips, (0, 0, 0), (0, -19 * curl + ((17)) * lift, 0))
        nod(spine, (18 * curl - 8 * stretch, 0, 0))
        nod(head, (19 * curl - 9 * lift, -12 * curl, 8 * stretch))
        nod(tail, (15 * curl, 18 * lift, 20 * curl))
        yawn = bump(0.22, 0.47, 0.75, t)
        nod(jaw, (12 * yawn, 0, 0))
        mouth_pose(yawn, True)
        for j, s in enumerate([-1, 1]):
            sh, el, wr = arms[j]
            dt = t - j * 0.033
            reach = bump(0.32, 0.602, 0.946, dt)
            nod(
                sh,
                (-15 * curl - 7 * reach, s * 11 * curl - s * 12 * reach, 0),
                (s * (8 * reach - 12 * curl), 19 * reach, 9 * curl),
            )
            nod(el, (-16 * curl, -s * 24 * reach, 0))
            nod(wr, (10 * yawn, -s * 13 * reach, 0))
            nod(ears[j], (-18 * curl, s * 18 * curl, 0))
            nod(brows[j], (0, 0, 0), (0, 3 * yawn, 0))
            shut_eye(j, max(1 - smooth(0.18, 0.45, dt), bump(0.41, 0.52, 0.68, dt), bump(0.73, 0.77, 0.85, dt)))
            nod(legs[j][0], (((-8)) * curl, 0, 0))
            nod(legs[j][1], (65 * curl, 0, 0))
    elif k == 8:
        stride = t * pi * ((4))
        wt = beat(0, 0.15, 0.78, 1, t)
        wave = sin(stride) * wt
        lift = wt * ((7 * sin(stride)))
        yaw = beat(0.08, 0.42, 0.72, 1, t)
        chest = beat(0.04, 0.33, 0.68, 1, t)
        turn = beat(0, 0.22, 0.59, 1, t)
        nod(hips, (0, 0, 49 * yaw - 4 * wave), (3.8 * wave, lift, 0))
        nod(spine, (0, 1.7 * wave, 6 * wave + 42 * chest - 49 * yaw))
        nod(head, (2 * wave, 0, 32 * turn - 42 * chest))
        nod(tail, (0, 0, -13 * wave))
        for j, s in enumerate([-1, 1]):
            nod(gaze[j], (0, 0, 9 * beat(0, 0.09, 0.27, 0.58, t)))
            nod(arms[j][0], (s * 19 * wave, (-s * 32 * wave), 0))
            nod(arms[j][1], (-11 * max(0, -s * wave), 0, 0))
            up = max(0, -s * wave)
            nod(legs[j][0], (s * ((7)) * wave, 0, 0))
            nod(legs[j][1], (19 * up, 0, 0))
            shut_eye(j, bump(0.056, 0.114, 0.211, t - 0.012 * j))


def world(x):
    return np.array(x)[..., [0, 2, 1]] * [100, 100, -100]


def sample_motion():
    P = np.eye(4)
    P[:3, :3] = np.array([[1, 0, 0], [0, 0, -1], [0, 1, 0]]) * 0.01
    inv = np.linalg.inv(P)

    def global_pose(o):
        return global_pose(o.parent) @ np.array(o.matrix_basis) if o else np.eye(4)

    result = []
    for o in bones:
        rest = np.eye(4)
        rest[:3, 3] = -np.array(o["centre"])
        result.append((inv @ global_pose(o) @ rest @ P)[:3])
    return np.stack(result)


counts = [61, 65, 41, 51, 25, 19, 37, 69, 52]


def library():
    samples = []
    for k, N in enumerate(counts):
        for t in np.linspace(0, 1, N):
            clip(t, k)
            samples.extend([0, 0, 0, 0])
            samples.extend(sample_motion().ravel())
    pivots = [v for b in carriers for v in [*world(b["centre"]), 0]]
    data = np.array([30] + counts + [center_y, floor_y] + pivots + samples, "<f4").tobytes()
    return bytearray(b"MCM7" + struct.pack("<I", len(data)) + data)


def weights(name, idx, p):
    # Two-bone smooth binding, continuous through the shoulders, hips, eyelids and neck.
    x, y, z = p.T
    ids = np.full(len(p), idx)
    other = np.zeros_like(ids)
    w = np.zeros(len(p))
    if name.startswith(("Contour", "Cape", "Scarf")):
        other[:] = 2
        # One continuous drape. A raised side draws the adjacent folds with it.
        # No detached palms, shoulder seams, or rigid sleeves.
        w = step(-16, 16, y)
        skirt = y < -16
        ids[skirt] = 1
        other[skirt] = np.where(x[skirt] < 0, 3, 4)
        w[skirt] = (step(-16, -67, y) * step(19, 78, np.abs(x)))[skirt]
    elif name.startswith("Arm"):
        other[:] = idx + 2
        w = step(-24, -53, y)
        distal = y <= -53
        ids[distal] = idx + 2
        other[distal] = idx + 4
        w[distal] = step(-53, -68, y[distal])
    elif name.startswith("Calf"):
        other[:] = idx + 2
        w = step(-79, -96, y)
        distal = y <= -96
        ids[distal] = idx + 2
        other[distal] = idx + 4
        w[distal] = step(-96, -111, y[distal])
        ids[y <= -113] = idx + 4
        w[y <= -113] = 0
    return ids, other, w


def armature():
    meshes = [o for o in D.objects if o.type == "MESH" and o.parent in bones]
    rig = put(D.objects.new("Buddy", D.armatures.new("Buddy")), None, (0, 0, 0))
    C.view_layer.objects.active = rig
    O.object.mode_set(mode="EDIT")
    for i, b in enumerate(bones):
        joint = rig.data.edit_bones.new(str(i))
        joint.head = b["centre"]
        joint.tail = joint.head + Vector((0, 0.08, 0))
    O.object.mode_set(mode="OBJECT")
    for i, b in enumerate(bones):
        c = rig.pose.bones[str(i)].constraints.new("COPY_TRANSFORMS")
        c.target = b
    for o in meshes:
        if not o.name.startswith(("Contour", "Calf", "Arm", "Cape", "Scarf")):
            continue
        idx = bones.index(o.parent)
        o.parent = None
        o.location = (0, 0, 0)
        p = np.empty(len(o.data.vertices) * 3, "f")
        o.data.vertices.foreach_get("co", p)
        ids, other, w = weights(o.name, idx, world(p.reshape(-1, 3)))
        groups = {i: o.vertex_groups.new(name=str(i)) for i in np.unique(np.r_[ids, other])}
        for k, (i, j, v) in enumerate(zip(ids, other, w)):
            if v < 1:
                groups[i].add([k], 1 - v, "REPLACE")
            if v > 0:
                groups[j].add([k], v, "REPLACE")
        o.modifiers.new("Skin", "ARMATURE").object = rig


if os.environ.get("EXPORT"):
    # Bind-pose export. Keep each expressive control separate from the body rig.
    import struct, zlib, base64
    from mathutils.bvhtree import BVHTree

    buf = library() if slot == 1 else bytearray(b"MCA1")

    def collect(o, idx):
        d = o.data
        p = np.empty(3 * len(d.vertices), "f")
        d.vertices.foreach_get("co", p)
        p = world(p.reshape(-1, 3))
        normals = np.empty(p.size, "f")
        d.vertices.foreach_get("normal", normals)
        n = unit(world(normals.reshape(-1, 3)))
        if "loops" in o:
            # Independently close each thread loop below the underlying fabric.
            stride = int(o["stride"])
            loops = int(o["loops"])
            sides = 4
            verts = p.reshape(loops, stride, 3)
            normals = n.reshape(loops, stride, 3)
            rgba = np.empty(len(p) * 4, "f")
            d.color_attributes["Pigment"].data.foreach_get("color", rgba)
            colors = rgba.reshape(loops, stride, 4)[:, :, :3]
            f = grid(verts[0].reshape(-1, sides, 3))
            f = np.vstack([f[:, [0, 1, 2]], f[:, [0, 2, 3]]])
            cap = []
            for k in range(1, sides - 1):
                cap.extend([[0, k + 1, k], [stride - sides, stride - sides + k, stride - sides + k + 1]])
            f = np.vstack([f, cap])
            triangles = np.vstack([f + j * stride for j in range(loops)])
            c = colors.reshape(-1, 3)
            c = 255 * np.where(c < 0.0031308, 12.92 * c, 1.055 * np.maximum(0, c) ** (1 / 2.4) - 0.055)
            return 4, p, n, c, triangles, np.column_stack([np.full(len(p), idx), np.zeros((len(p), 2))])
        # Resample parametric grids without changing edges.
        quads = np.empty(len(d.polygons) * 4, "i")
        d.polygons.foreach_get("vertices", quads)
        m = int(max(quads[:4])) - 1
        rows = len(p) // m
        wrap = len(quads) // 4 == (rows - 1) * m
        assert len(p) == m * rows, o.name
        shape = (rows, m, 3)
        keep = 0.52
        if o.name.startswith(("Contour", "Lid", "Eye", "Paw", "Calf", "Arm", "Tongue", "Smile")):
            keep = 0.73
        if o.name.startswith(("Knit", "Helm", "Visor", "Band")):
            keep = 1.0
        a = np.unique(np.rint(np.linspace(0, rows - 1, max(4, round(rows * keep)))).astype(int))
        b = np.unique(np.rint(np.linspace(0, m - 1, max(6, round(m * keep)))).astype(int))
        points = p.reshape(shape)[a][:, b]
        norm = n.reshape(shape)[a][:, b]
        f = grid(points, wrap)
        f = np.vstack([f[:, [0, 1, 2]], f[:, [0, 2, 3]]])
        xy = points.reshape(-1, 3)
        ns = norm.reshape(-1, 3)
        if wrap:
            r0 = np.arange(len(b))
            r1 = r0 + len(xy) - len(b)
            f = np.vstack([f, vec(np.roll(r0, -1), r0, len(xy)), vec(r1, np.roll(r1, -1), len(xy) + 1)])
            # Inset caps remain independent of a trim's central guide curve.
            start = points[0].mean(0)
            end = points[-1].mean(0)
            xy = np.vstack(
                [xy, start + 0.007 * unit(start - points[1].mean(0)), end + 0.007 * unit(end - points[-2].mean(0))]
            )
            ns = np.vstack([ns, unit(xy[-2] - points[1].mean(0)), unit(xy[-1] - points[-2].mean(0))])
        else:
            # Give jacket panels, rotating eyelids and the mouth lining an inner wall.
            r = np.arange(len(xy)).reshape(len(a), len(b))
            rim = np.r_[r[0, :-1], r[:-1, -1], r[-1, :0:-1], r[:0:-1, 0]]
            j = np.roll(rim, -1)
            wallCount = len(xy)
            f = np.vstack(
                [f, f[:, ::-1] + wallCount, vec(j, rim, rim + wallCount), vec(j, rim + wallCount, j + wallCount)]
            )
            xy = np.vstack([xy, xy - 0.27 * ns])
            ns = np.vstack([ns, -ns])

        mat = o.data.materials[0]
        kind = (
            2
            if mat in [plum, metal, gold, spark, dark]
            else (
                4
                if o.name.startswith(
                    (
                        "Knit",
                        "Scarf",
                        "Ribbon",
                        "Strap",
                        "Shell",
                        "Cap",
                        "Leaf",
                        "Headband",
                        "Badge",
                        "Cone",
                        "Bell",
                    )
                )
                else 0
            )
        )
        v = np.broadcast_to(mat.diffuse_color[:3], xy.shape)
        if "Pigment" in d.color_attributes:
            rgba = np.empty(len(p) * 4, "f")
            d.color_attributes["Pigment"].data.foreach_get("color", rgba)
            g = rgba.reshape(rows, m, 4)[a][:, b, :3]
            v = (
                np.vstack((g.reshape(-1, 3), g[0].mean(0), g[-1].mean(0)))
                if wrap
                else np.tile(g.reshape(-1, 3), (2, 1))
            )
        c = 255 * np.where(v < 0.0031308, 12.92 * v, 1.055 * np.maximum(0, v) ** (1 / 2.4) - 0.055)
        first, second, w = weights(o.name, idx, xy)
        b = np.column_stack([first, second, np.rint(255 * w)])
        return kind, xy, ns, c, f, b

    def pack(kind, p, n, c, f, b):
        assert len(p) < 65536 and f.max() < len(p) and np.isfinite(p).all()
        u = np.column_stack([p, n, np.zeros((len(p), 2))]).astype("<f4").view("u1")
        v = b[:, 2]
        pad = np.zeros((len(p), 2))
        data = np.column_stack(
            [u, np.clip(c, 0, 255), np.full(len(p), 255), 255 - v, v, pad, b[:, :2], pad]
        ).astype("u1")
        assert data.shape == (len(p), 44)
        buf.extend(struct.pack("<BBHI", 10, kind, len(p), f.size))
        buf.extend(data.tobytes())
        buf.extend(f.astype("<u2").tobytes())

    parts = []
    for o in list(D.objects):
        if o.type == "MESH" and o.parent in bones and o["piece"] == slot:
            parts.append(collect(o, bones.index(o.parent)))

    def merge(lst):
        _, P, N, K, F, B = zip(*lst)
        offsets = np.cumsum([0] + [len(x) for x in P])
        return (
            np.vstack(P),
            np.vstack(N),
            np.vstack(K),
            np.vstack([j + k for j, k in zip(F, offsets)]),
            np.vstack(B),
        )

    p, n, c, f, b = merge(parts)
    print("Body mesh", len(p), len(f), flush=True)
    tree = BVHTree.FromPolygons(p.tolist(), f.tolist(), all_triangles=True)
    shadow = np.zeros(len(p))
    for k in range(18):
        h = (k + 0.5) / 9 - 1
        r = (1 - h * h) ** 0.5
        d = np.array([np.cos(k * 2.39996) * r, h, np.sin(k * 2.39996) * r])
        factor = n @ d
        ids = np.flatnonzero((factor > 0.1) & (b[:, 0] < 18))
        cast = tree.ray_cast
        distances = np.fromiter((cast(x, d, 32)[3] or 32 for x in p[ids] + n[ids] * 0.35), float)
        shadow[ids] += np.maximum(0, factor[ids]) * (1 - distances / 32)
    ao = 1 - np.minimum(0.58, 0.069 * shadow)
    loc = 0
    for _kind, pts, _, color0, _, _ in parts:
        gain = ao[loc : loc + len(pts)]
        # Keep the moving eyelid clear of contact shadow at blink time.
        if _kind == 4:
            gain = 0.74 + 0.26 * gain
        if _kind == 0:
            eyeZone = (
                (np.abs(np.abs(pts[:, 0]) - 25) < 15) & (pts[:, 1] > 33) & (pts[:, 1] < 60) & (pts[:, 2] > 20)
            )
            gain[eyeZone] = 0.87 + 0.13 * gain[eyeZone]
        color0[:] *= gain[:, None]
        loc += len(pts)
    for k in (0, 2, 4):
        group = []
        size = 0
        for part in parts:
            if part[0] != k:
                continue
            if size + len(part[1]) > 63000:
                pack(k, *merge(group))
                group = []
                size = 0
            group.append(part)
            size += len(part[1])
        if group:
            pack(k, *merge(group))
    (out / f"part-{slot}.mesh.b64").write_bytes(base64.encodebytes(zlib.compress(buf, 6)))

else:
    armature()
    for f in range(1, 146):
        performance(f)
        for o in set(bones):
            for attr in ("location", "rotation_euler", "scale"):
                o.keyframe_insert(data_path=attr, frame=f)
    for f, label in [
        (1, "Listen"),
        (21, "Curious"),
        (42, "Anticipation"),
        (59, "Wave"),
        (88, "Settle"),
        (102, "Wink"),
        (132, "Breathe"),
    ]:
        scene.timeline_markers.new(label, frame=f)
    scene.frame_set(1)
    scene = C.scene
    scene.render.engine = "CYCLES"
    prefs = C.preferences.addons["cycles"].preferences
    try:
        prefs.compute_device_type = "OPTIX"
        prefs.refresh_devices()
        if any(dev.type == "OPTIX" for dev in prefs.devices):
            for dev in prefs.devices:
                dev.use = dev.type == "OPTIX"
            scene.cycles.device = "GPU"
    except (TypeError, RuntimeError):
        scene.cycles.device = "CPU"
    scene.cycles.samples = int(os.environ.get("SAMPLES", "6"))
    scene.cycles.max_bounces = 4
    scene.cycles.diffuse_bounces = 2
    scene.cycles.use_denoising = True
    scene.cycles.use_adaptive_sampling = True
    scene.cycles.adaptive_threshold = 0.085
    scene.cycles.use_preview_denoising = True
    scene.view_settings.view_transform = "AgX"
    scene.view_settings.look = "AgX - Medium High Contrast"
    scene.view_settings.exposure = -0.45
    scene.render.resolution_x = scene.render.resolution_y = int(os.environ.get("SIZE", "640"))
    scene.render.resolution_percentage = 100
    scene.render.use_persistent_data = True
    scene.world = D.worlds.new("Lavender cove")
    scene.world.use_nodes = True
    scene.world.node_tree.nodes["Background"].inputs[0].default_value = (0.72, 0.86, 1.0, 1)
    scene.world.node_tree.nodes["Background"].inputs[1].default_value = 0.66

    def light(pt, energy, size, c, focus=(0, 33, 0)):
        O.object.light_add(type="AREA", location=blend(pt))
        obj = C.object
        obj.rotation_euler = (Vector(blend(focus)) - obj.location).to_track_quat("-Z", "Y").to_euler()
        obj.data.energy = energy
        obj.data.color = c
        obj.data.size = size

    light((-325, 323, 325), 555, 3.7, (1.0, 1.0, 1.0))
    light((285, 159, 314), 36, 3.8, (0.78, 0.88, 1.0))
    light((215, 146, -263), 342, 2.7, (0.8, 0.78, 1))
    light((-243, 115, -147), 46, 2.0, (1, 0.81, 0.72))
    light((-29, 4, 355), 12, 1.5, (0.95, 0.89, 1))
    # Long silkbox reflections across the irregular pleats.
    light((-105, 35, 376), (62), (0.91), (0.86, 0.96, 1.0))
    C.object.data.shape = "RECTANGLE"
    C.object.data.size_y = 4.25
    O.object.camera_add()
    cam = C.object
    scene.camera = cam
    cam.data.lens = 85
    ground = mat("Cyclorama", "dee9ff", 0.82)
    gs = ground.node_tree.nodes.get("Principled BSDF")
    gs.inputs["Emission Color"].default_value = (0.664, 0.835, 1.57, 1)
    gs.inputs["Emission Strength"].default_value = 2.94
    ring = loft(
        [
            (-154, 0, 0, 0.001, 0.001),
            (-153, 0, 0, 430, 430),
            (-146, 0, 0, 495, 495),
            (-87, 0, 0, 570, 570),
            (75, 0, 0, 620, 620),
            (850, 0, 0, 640, 640),
        ]
    )
    wall = geo("Cove", ring, grid(ring, reverse=True), ground, None)
    wall.location.z = 0.32
    wall.visible_diffuse = False
    wall.visible_shadow = False
    wall.visible_glossy = False

    scene.render.image_settings.file_format = "PNG"

    def camera(angle=0, tilt=0, close=0):
        scene.world.node_tree.nodes["Background"].inputs[1].default_value = 0.34
        cam.data.type = "ORTHO" if close == 2 else "PERSP"
        if close == 2:
            cam.data.ortho_scale = 2.112
            wall.visible_camera = True
            wall.scale = (2.45, 2.45, 1)
            wall.location = Vector(blend([0, 0, -330]))
            scene.world.node_tree.nodes["Background"].inputs[1].default_value = 0.34
            cam.location = blend([0, 68.5, 730])
            cam.rotation_euler = (pi / 2, 0, 0)
            return
        a = math.radians(angle)
        t = math.radians(tilt)
        pivot_pt = np.array([0, 65, 0]) if close else np.array([0, center_y, 0])
        wall.scale = (2.45, 2.45, 1)
        wall.visible_camera = tilt > -13
        wall.rotation_euler[2] = a
        wall.location = Vector(blend([-sin(a) * 350, 31, -cos(a) * 350]))
        cam.location = blend(
            pivot_pt + (448 if close else 758) * np.array([sin(a) * cos(t), sin(t), cos(a) * cos(t)])
        )
        cam.rotation_euler = (Vector(blend(pivot_pt)) - cam.location).to_track_quat("-Z", "Y").to_euler()

    def snap(name):
        scene.render.filepath = str(out / (name + ".png"))
        O.render.render(write_still=True)

    # Inventory thumbnails show one piece alone, framed at its own center.
    objects = [o for o in D.objects if o.type == "MESH" and "piece" in o and o != wall]
    for o in objects:
        o.hide_render = o["piece"] != slot
        o.hide_set(o["piece"] not in {1, slot})

    def item_camera():
        bounds = np.array(
            [tuple(o.matrix_world @ Vector(pt)) for o in objects if o["piece"] == slot for pt in o.bound_box]
        )
        target = (bounds.max(axis=0) + bounds.min(axis=0)) / 2
        cam.data.type = "ORTHO"
        tilt = 0.22 if slot in range(11, 19) else 0.04
        cam.data.ortho_scale = max(np.ptp(bounds[:, 0]), np.ptp(bounds[:, 2]) + tilt * np.ptp(bounds[:, 1])) * 1.18
        cam.location = Vector(target) + Vector([0, -7, 7 * tilt])
        cam.rotation_euler = (Vector(target) - cam.location).to_track_quat("-Z", "Y").to_euler()
        wall.visible_camera = False
        scene.render.film_transparent = True

    camera(0, 0, False)
    if os.environ.get("SAVE"):
        O.wm.save_as_mainfile(filepath=str(out / f"Part-{slot}.blend"), compress=True)
    for shot in sys.argv[1:]:
        a, t, c, *f = map(int, shot.split("_"))
        scene.frame_set(f[0] if f else 1)
        if c == 3:
            item_camera()
        else:
            for obj in objects:
                obj.hide_render = obj["piece"] not in {1, slot}
            scene.render.film_transparent = False
            camera(a, t, c)
        snap(f"item-{slot}-{shot}")

# Copyright (C) 2026 Pilipala. SPDX-License-Identifier: GPL-3.0-only
"""Offline Blender 5.2 character workshop. Run using Python 3.13 with bpy,
NumPy, Pillow and SciPy installed, e.g. python ios/sculpt_companions.py 1 4 --save.
Builds an editable sculpt with skinning, atlas UVs and groomed silhouette.
No Blender dependency on the device or in CI. The gift (slot 0) is separate.
"""
from pathlib import Path
import argparse
import base64
import struct
import zlib

import bpy
from PIL import Image
import numpy as np
from mathutils.bvhtree import BVHTree
from scipy.interpolate import CubicSpline, PchipInterpolator
from scipy.sparse import coo_matrix
from scipy.sparse.csgraph import connected_components

BASE = Path(__file__).resolve().parent
RES = BASE / 'Sources/MarcoMovieIOS/Resources'
STUDIO = BASE / '.build/MarcoStudio'
STUDIO.mkdir(parents=True, exist_ok=True)
NAMES = ['Gift','Riff','Prism','Bass','Flash','Vega','Boo','Volt','Echo']
SKIN = 10
MATTE, FUR = 0, 3
pi = np.pi
# Y is up, Z toward the viewer in the application's coordinates.
def blender(a):
    return np.asarray(a)[..., [0,2,1]] * [1,-1,1]


def world(a):
    return np.asarray(a)[..., [0,2,1]] * [1,1,-1]


def unit(a):
    return a / np.maximum(np.linalg.norm(a, axis=-1, keepdims=True), 1e-6)


def vec(x,y,z):
    return np.stack(np.broadcast_arrays(x,y,z), -1)


def rgb(c):
    return np.array(list(bytes.fromhex(c)), float) if isinstance(c,str) else np.asarray(c)


def lerp(c,d,w):
    return rgb(c) + (rgb(d) - rgb(c)) * np.clip(w,0,1)[...,None]


def fade(x,l,r):
    t = np.clip((x-l)/(r-l),0,1)
    return t*t*(3-2*t)


def grid(p, closed=True):
    rows, cols = p.shape[:2]
    a = np.arange((rows-1)*cols).reshape(rows-1,cols)
    b = np.roll(a,-1,1)
    if not closed:
        a,b = a[:,:-1], b[:,:-1]
    return np.stack([a,b,b+cols,a+cols],-1).reshape(-1,4)


def merge(p,faces):
    cage.append((p.reshape(-1,3),faces))


def sweep(keys,ratio=1.,steps=20,sides=16):
    """Curved tapered strokes for sculpting and for the fur guides."""
    pts = np.asarray(keys,float)
    q = np.linspace(0,len(pts)-1,steps)
    path = CubicSpline(np.arange(len(pts)),pts[:,:3],bc_type='natural')(q)
    r = PchipInterpolator(np.arange(len(pts)),pts[:,3])(q)[:,None,None]
    tangent = unit(np.gradient(path,axis=0))
    axis = unit(np.cross(tangent, [0,0,1]))
    other = unit(np.cross(tangent,axis))
    t = (np.arange(sides)*2*pi/sides)[None,:,None]
    p = path[:,None,:] + r*(np.cos(t)*axis[:,None,:]+ratio*np.sin(t)*other[:,None,:])
    # Close the ends even on bent, asymmetric limbs.
    return p, grid(p)


def stroke(keys,ratio=1):
    keys = np.asarray(keys,float)
    d = unit(keys[1,:3]-keys[0,:3])
    e = unit(keys[-1,:3]-keys[-2,:3])
    keys = np.vstack([np.r_[keys[0,:3]-d*keys[0,3]*.6,.01],keys,np.r_[keys[-1,:3]+e*keys[-1,3]*.64,.01]])
    p,f = sweep(keys,ratio,steps=29)
    p[0] = p[0].mean(0)
    p[-1] = p[-1].mean(0)
    merge(p,f)


def form(rows,detail=None):
    # A single uninterrupted section drawing for the entire body.
    keys = np.asarray(rows)
    y = np.linspace(keys[0,0],keys[-1,0],78)[:,None]
    w,d,x0,z0 = np.moveaxis(PchipInterpolator(keys[:,0],keys[:,1:])(y),-1,0)
    a = np.arange(80)[None,:]*pi/40
    x = x0 + w*np.sin(a)
    z = z0 + d*np.cos(a)
    if detail:
        x,y,z = detail(x,y,z,a)
    p = vec(x,y,z)
    p[0] = p[0].mean(0)
    p[-1] = p[-1].mean(0)
    merge(p,grid(p))


def mesh_object(name,p,faces):
    mesh = bpy.data.meshes.new(name)
    mesh.from_pydata(blender(p).reshape(-1,3).tolist(),[],faces.tolist())
    mesh.update()
    obj = bpy.data.objects.new(name,mesh)
    bpy.context.collection.objects.link(obj)
    return obj


def focus(obj):
    bpy.ops.object.select_all(action='DESELECT')
    obj.select_set(True)
    bpy.context.view_layer.objects.active = obj


def sculpt():
    vs, fs, count = [], [], 0
    for p,f in cage:
        vs.append(p)
        fs.append(f+count)
        count += len(p)
    obj = mesh_object('01 • Silhouette',np.vstack(vs),np.vstack(fs))
    focus(obj)
    # Fuse the strokes in Blender's OpenVDB volume before smoothing and
    # reducing the result. The lids follow their own soft bone weights.
    obj.data.remesh_voxel_size = 1.62
    obj.data.use_remesh_preserve_volume = True
    bpy.ops.object.voxel_remesh()
    for kind in ['SMOOTH','DECIMATE']:
        mod = obj.modifiers.new(kind, kind)
        if kind == 'SMOOTH':
            mod.factor = .81
            mod.iterations = 7
        else:
            mod.ratio = min(1.,28900 / len(obj.data.vertices))
        bpy.ops.object.modifier_apply(modifier=mod.name)
    mesh = obj.data
    p = np.empty(3*len(mesh.vertices),np.float32)
    mesh.vertices.foreach_get('co',p)
    p = world(p.reshape(-1,3))
    mesh.calc_loop_triangles()
    f = np.empty(3*len(mesh.loop_triangles),np.int32)
    mesh.loop_triangles.foreach_get('vertices',f)
    f = f.reshape(-1,3)
    bpy.data.objects.remove(obj,do_unlink=True)
    graph = coo_matrix((np.ones(len(f)*3),(f.ravel(),f[:,[1,2,0]].ravel())),shape=(len(p),len(p)))
    n,ids = connected_components(graph,directed=False)
    if n > 1:
        sizes = np.bincount(ids)
        assert (sizes.sum()-sizes.max()) < 30, (idx,sizes)
        keep = ids==sizes.argmax()
        f = (np.cumsum(keep)-1)[f[keep[f[:,0]]]]
        p = p[keep]
    normal = unit(np.cross(p[f[:,1]]-p[f[:,0]],p[f[:,2]]-p[f[:,0]]))
    ns = np.zeros_like(p)
    for i in range(3):
        np.add.at(ns,f[:,i],normal)
    return p, f, unit(ns)


# Coordinates on the three original costume plates. Body, skull, two arms,
# tail, lids and the two ear tips can move independently. Frames store
# atlas, center x/y, height, left/right eye and approximate eye radius.
FRAMES = {
    1:(0,532,717,1160,(439,516),(636,516),43),
    2:(1,368,393,730,(296,271),(450,271),32),
    3:(1,975,393,730,(904,273),(1057,260),32),
    4:(1,1579,391,741,(1499,258),(1636,253),30),
    5:(2,286,354,640,(215,218),(351,220),27),
    6:(2,826,350,552,(765,304),(897,298),29),
    7:(2,1336,348,660,(1341,253),(1341,253),55),
    8:(2,1905,325,560,(1846,242),(1964,242),30),
}
# Each rail is a horizontal cross-section in illustration space. Entries
# are y, left, right, half depth, optional forward offset. Positive Z
# always faces the viewer. Depth is modelled independently of the atlas.
RIBS = {
 1:[(306,510,563,25),(336,425,654,132),(388,367,709,183),(475,310,761,204),
    (538,293,780,196),(597,316,756,187),(654,372,698,148),(697,436,624,114),
    (737,370,655,135,-22),(825,358,640,143,-32),(901,341,630,142,-34),
    (965,332,629,141,-31),(1038,335,617,124,-29),(1090,412,576,62,-22),(1100,483,493,6,-22)],
 2:[(88,365,376,14),(112,280,459,82),(172,228,513,129),(243,209,533,142),
    (310,213,529,144),(361,246,497,126),(399,295,447,80),(419,287,456,84,-16),
    (478,263,470,100,-14),(557,242,484,109,-10),(606,247,477,99,-11),
    (642,318,435,65,-16),(657,368,375,6,-19)],
 3:[(107,957,974,7),(131,895,1048,82),(175,844,1094,123),(249,829,1113,139),
    (314,837,1125,130),(365,872,1096,106),(400,922,1053,64),(419,882,1065,83,-12),
    (493,853,1084,103,-8),(552,837,1097,111,-5),(602,840,1089,100,-6),
    (641,923,1010,49,-14),(648,964,976,10,-16)],
 4:[(79,1551,1582,8),(112,1482,1680,98),(183,1428,1708,129),(245,1412,1725,131),
    (310,1411,1723,127),(361,1465,1689,110),(392,1517,1635,71),(415,1474,1655,77,-9),
    (479,1464,1670,78,-22),(558,1438,1685,98,-18),(616,1462,1673,84,-25),
    (641,1527,1606,43,-33),(653,1563,1576,9,-29)],
 5:[(79,274,288,8),(111,205,371,78),(165,157,410,115),(228,134,430,136),(271,144,426,129),
    (311,172,401,109),(342,213,353,77),(361,187,371,87,-13),
    (422,184,367,88,-7),(494,174,360,91,-3),(545,169,360,80,-12),(576,245,308,37,-11),(582,263,278,6,-11)],
 6:[(93,812,828,12),(128,749,888,72),(189,702,940,112),(260,671,969,138),
    (317,665,974,142),(386,664,977,146),(441,675,979,146),(499,662,993,158),
    (542,638,1009,167),(568,655,990,163),(580,673,980,142),(587,811,850,17)],
 7:[(86,1322,1340,8),(113,1261,1406,69),(172,1209,1463,109),(237,1192,1480,125),
    (292,1198,1483,122),(338,1222,1452,92),(371,1274,1406,65),(389,1250,1422,76,-20),
    (445,1235,1444,88,-24),(512,1231,1455,92,-23),(565,1234,1459,78,-22),
    (594,1295,1390,41,-17),(601,1334,1356,7,-19)],
 8:[(122,1900,1918,12),(149,1836,1973,69),(192,1799,2010,94),(240,1784,2027,105),
    (281,1798,2012,96),(324,1831,1981,70),(343,1852,1958,47),
    (375,1834,1973,65,-9),(449,1819,1991,73,-14),(492,1831,1986,65,-15),
    (522,1876,1941,34,-15),(532,1899,1911,7,-13)]
}


def coordinates(v):
    return (np.asarray(v)-[cx,cy,0])*[scale,-scale,scale]


def rail(points,flat=1):
    rows = np.array(points,dtype=float)
    rows[:,:3] = coordinates(rows[:,:3])
    rows[:,3] *= scale
    stroke(rows,flat)


def repeat(points,center,flat=1):
    for sign in [-1,1]:
        rail([(center+sign*h,y,z,r) for h,y,z,r in points],flat)


def face(x,y,z,a):
    u,v = x/scale+cx, cy-y/scale
    front = np.maximum(0,np.cos(a))
    def lobe(h,k,rx,ry):
        return np.exp(-((u-h)/rx)**2-((v-k)/ry)**2)
    d = np.zeros_like(u)
    for h,k in [eyeL,eyeR][:1 if idx==7 else 2]:
        dist = np.sqrt(((u-h)/radius)**2 + ((v-k)/(radius*.97))**2)
        d += radius*(.4*np.exp(-(dist/.78)**2)-.21*np.exp(-((dist-1.03)/.3)**2))
        d += radius*.40*lobe(h,k-radius*1.12,radius*1.4,radius*.5)
        d += radius*.4*lobe(h+.64*np.sign(h-cx)*radius,k+1.32*radius,radius*1.55,radius*.65)
    if idx==1:
        d += 51*lobe(538,564,71,52)+30*lobe(492,589,39,27)+30*lobe(579,589,40,27)
        d += .53*radius*np.exp(-((v-454+abs(u-534)*.31-41)/32)**2-((abs(u-534)-104)/72)**2)
        d += 21*lobe(536,645,97,44)
    if idx==2:
        d += 39*lobe(371,310,56,27)+18*lobe(375,351,68,40)
        d += 25*fade(v,207,225)*fade(v,324,307)*fade(abs(u-370),176,148)
    if idx==3:
        d += 37*lobe(984,298,43,30)+21*lobe(983,337,113,38)
    if idx==4:
        d += 28*lobe(1573,289,39,24)+15*lobe(1574,361,61,26)-14*lobe(1574,331,49,14)
        d += 27*lobe(1485,159,81,72)
    if idx==5:
        d += 30*lobe(282,245,43,25)+19*lobe(282,286,60,43)
        d += 16*fade(v,146,167)*fade(v,254,238)
    if idx==6:
        d += 33*lobe(834,396,34,31)-20*lobe(832,368,52,15)
        d += 26*fade(v,266,227)*fade(v,106,195)
        # A continuous scalloped skirt with radial folds, also on the back.
        cuff = fade(v,391,550)
        wave = (np.sin(9*a+1.2)+.23*np.sin(18*a+2))*cuff
        return (x+scale*wave*9*np.sin(a),y+scale*cuff*(14*wave-15*np.cos(a)),
                z+scale*(d*front+wave*13*np.cos(a)))
    if idx==7:
        d += 14*lobe(1338,248,65,55)-12*lobe(1336,326,47,16)
        d += 40*(lobe(1264,149,58,48)+lobe(1411,149,58,48))
    if idx==8:
        d += 30*lobe(1906,273,34,23)+18*lobe(1906,304,49,23)
        d += 16*lobe(1853,211,39,14)+16*lobe(1960,211,39,14)
    return x,y,z+d*scale*front**.7


def anatomy():
    rows = [[(cy-y)*scale,(r-l)*scale/2,d*scale,((r+l)/2-cx)*scale,(off or [0])[0]*scale]
            for y,l,r,d,*off in RIBS[idx][::-1]]
    form(rows,face)
    if idx==1:
        repeat([(144,395,-23,81),(213,345,-37,69),(260,278,-33,37),(282,242,-25,6)],535,.69)
        for a,b in [(522,43),(571,28),(625,12)]:
            repeat([(190,a,1,49),(239,a+5,9,24),(254+b*.48,a+15,7,3)],535,.87)
        for x,y,side in [(477,239,-28),(518,184,-11),(550,161,9),(580,211,26),(600,264,26)]:
            rail([(529+side,345,57,42),(x,287,62,36),(x-4,y+19,46,17),(x+6,y,34,2)])
        rail([(400,749,1,62),(333,786,31,54),(307,861,63,47),(341,825,114,41),(380,799,145,35)])
        rail([(621,775,-39,53),(655,848,-17,55),(689,921,8,48),(691,981,24,39),(680,1050,51,48),(659,1092,64,20)])
        for j in range(3):
            rail([(649+j*26,1032,68,17),(639+j*27,1075,77,16),(631+j*29,1096-j*5,71,9)])
        rail([(419,1000,-45,86),(392,1064,4,83),(417,1131,-36,65),(390,1197,-42,50),(355,1235,6,51),(319,1237,50,39)])
        rail([(539,1018,-65,79),(578,1073,1,81),(627,1130,-38,60),(663,1217,-37,53),(700,1246,10,55),(749,1256,48,39)])
        for x,y in [(345,1242),(711,1253)]:
            for j in [-1,0,1]:
                rail([(x+j*42,y,-3,33),(x+j*47,y-2,57,34),(x+j*51,y+5,84-12*abs(j),24)])
        rail([(516,1014,-119,66),(698,1010,-157,73),(838,945,-158,97),(903,824,-115,88),(876,749,-71,55),(804,730,-49,13)])
    if idx==2:
        for x,y,r in [(370,48,46),(236,86,33),(502,86,33),(195,167,31),(548,167,31),(174,248,30),(571,248,30),(187,301,26),(553,301,26),(215,354,21),(527,354,21)]:
            rail([(370+.64*(x-370),244+.64*(y-244),-18,r+6),(x,y,-26,r*.45),(x+(x-370)*.06,y+(y-244)*.072,-23,3)])
        for x,y,z in [(371,73,93),(284,130,105),(369,126,140),(457,130,105)]:
            rail([(x,y+50,z-24,24),(x,y+21,z+13,18),(x,y,z+19,4)])
        rail([(297,440,-8,51),(244,450,2,39),(186,432,28,37),(150,392,48,48)])
        for x,y in [(98,369),(117,339),(155,324),(199,352)]:
            rail([(153,401,49,23),(x,y+15,56,18),(x,y,57,10)])
        rail([(441,441,-15,43),(475,479,13,35),(519,548,45,34),(530,582,65,28)])
        for x,y in [(505,596),(528,618),(551,598)]:
            rail([(527,563,69,16),(x,y-9,80,12),(x,y,80,5)])
        rail([(359,597,-58,46),(479,634,-80,47),(563,606,-65,34),(614,557,-41,19),(617,503,-14,5)])
        for x,y in [(579,550),(600,523),(554,574)]:
            rail([(x+15,y+44,-53,20),(x,y,-21,5)])
        for x,y in [(255,410),(250,470),(241,525),(224,582),(491,435),(521,475)]:
            rail([((370+x*3)/4,y+29,-7,28),(x,y,0,5)])
    if idx==3:
        # Headband is intentionally hollow between the horns.
        rail([(783,247,-10,23),(795,141,-16,14),(865,68,-17,18),(967,51,-18,19),(1061,70,-16,19),(1137,144,-14,14),(1164,234,-5,24)],1.65)
        for x,y,s in [(801,290,-1),(1154,260,1)]:
            rail([(x,y-63,-3,35),(x,y,-2,42),(x+s*3,y+52,2,36)],1.97)
        rail([(859,155,31,32),(847,134,47,24),(845,102,55,4)])
        rail([(1052,132,40,31),(1065,115,53,22),(1070,82,58,5)])
        rail([(895,423,2,48),(807,424,23,41),(762,383,61,38),(746,330,74,31),(758,306,86,20)])
        rail([(1062,432,2,45),(1102,467,9,34),(1164,512,34,44)])
        for x,y in [(1204,462),(1235,526),(1209,557),(1175,572)]:
            rail([(1151,514,33,22),(x,y,56,13)])
        rail([(1007,579,-51,37),(1103,641,-61,30),(1157,635,-47,8)])
        rail([(1160,309,15,9),(1166,355,25,4),(1168,366,26,15)])
    if idx==4:
        for x,y,s in [(1410,136,-1),(1695,125,1)]:
            rail([(x-s*48,y+49,-29,58),(x,y,-21,57),(x+40*s,y-49,-12,24),(x+50*s,y-63,-13,4)],.58)
        rail([(1572,131,51,48),(1540,70,41,31),(1494,47,19,4)])
        rail([(1619,115,23,34),(1610,62,25,18),(1588,32,9,3)])
        rail([(1582,108,86,40),(1500,145,143,45),(1451,215,137,32),(1444,309,119,4)])
        rail([(1491,431,7,48),(1429,433,38,42),(1372,410,82,42)])
        for x,y in [(1341,353),(1304,400),(1336,439),(1365,451)]:
            rail([(1380,411,77,26),(x,y,101,14)])
        rail([(1636,439,-4,37),(1708,506,10,33),(1702,549,39,39)])
        rail([(1574,581,-64,55),(1709,619,-83,59),(1817,598,-58,61),(1827,516,-35,48),(1761,444,-20,6)])
        rail([(1611,412,43,25),(1669,419,48,25),(1722,404,41,4)])
        rail([(1635,410,53,21),(1692,450,54,22),(1714,476,46,5)])
    if idx==5:
        repeat([(89,156,-27,52),(135,112,-29,33),(163,65,-22,5)],286,.64)
        repeat([(113,221,0,26),(161,245,3,14),(176,238,2,3)],286)
        repeat([(99,263,0,37),(147,278,6,19),(166,294,7,4)],286)
        for x,y in [(319,43),(258,66),(350,72)]:
            rail([(283,142,23,38),(x-15,y+38,33,22),(x,y,19,4)])
        rail([(216,390,-1,36),(156,392,7,36),(112,436,19,30),(161,484,53,26)])
        rail([(350,389,0,35),(391,459,13,32),(405,510,24,28),(407,551,40,31)])
        rail([(281,539,-60,47),(398,571,-68,38),(464,539,-61,64),(485,470,-45,57),(470,410,-24,9)])
    if idx==6:
        rail([(697,416,-4,36),(666,450,21,31),(619,478,37,12)])
        rail([(948,418,-5,32),(994,383,14,32),(1037,332,25,14)])
        # Folded brim, turned over the whole back of the skull, no side gaps.
        form([(41,48,50,-3,0),(49,72,70,-3,0),(66,84,78,-4,0),
              (81,82,77,-4,0),(94,74,71,-4,0),(99,61,59,-4,0),
              (116,46,46,-4,0),(135,9,10,-6,0),(138,1,1,-6,0)])
    if idx==7:
        for x,y in [(1210,78),(1288,58),(1361,38),(1403,67),(1453,82),(1177,148),(1494,148),(1169,204),(1501,204),(1162,289),(1513,289),(1188,339),(1488,340)]:
            rail([(1336+.68*(x-1336),237+.64*(y-237),-12,34),(x,y,-11,9),(x+.079*(x-1336),y+.076*(y-237),-7,2)])
        rail([(1263,402,-16,34),(1207,455,18,30),(1259,442,78,32)])
        rail([(1410,404,-10,38),(1484,455,4,31),(1464,517,18,24)])
        rail([(1274,531,1,32),(1216,557,79,46),(1197,593,91,30)])
    if idx==8:
        for s in [-1,1]:
            rail([(1905+92*s,199,-36,50),(1905+128*s,156,-46,51),(1905+152*s,98,-55,35),(1905+180*s,55,-56,9)],.53)
            rail([(1905+60*s,397,0,32),(1905+94*s,423,24,28),(1905+76*s,417,60,32)])
            rail([(1905+34*s,474,-4,36),(1905+29*s,528,-3,22),(1905+26*s,568,16,20)])
            rail([(1905+96*s,264,1,23),(1905+132*s,271,11,7)])
        rail([(1901,150,32,20),(1919,102,30,4)])
    # Occiput, spines, swept locks and neck ruffs are part of the sculpt.
    # They have actual volume behind the forehead and follow the skull bones.
    if idx==1:
        for j in range(5):
            z = 20-37*j
            rail([(530,397,z*.72,50),(536,303+14*j,z,38),
                  (541-5*j,215+26*j,z-18,24),(548-5*j,171+33*j,z-42,3)])
    if idx==2:
        for y,z,r in [(139,-103,27),(193,-135,23),(314,-130,20),(361,-95,16),
                      (465,-105,20),(515,-118,18),(562,-110,15)]:
            rail([(370,y,z+31,r+4),(370,y,z,r),(370,y-17,z-38,3)])
    if idx in (4,5):
        mid = 1567 if idx==4 else 284
        for j in range(-2,3):
            x = mid+23*j
            rail([(x,159,-34,31),(x,115,-63,25),(x+14,89+8*abs(j),-89,13),
                  (x+23,73+11*abs(j),-115,2)])
    if idx==7:
        for x,y,z in [(1282,165,-90),(1395,132,-85),(1336,239,-111),(1280,290,-95),(1390,295,-95)]:
            rail([(x,y,z+28,29),(x,y,z-9,21),(x+(x-1336)*.22,y-21,z-39,2)])
    if idx==8:
        for j in (-1,0,1):
            rail([(1905+j*20,165,-29,20),(1910+j*20,141,-48,14),(1922+j*19,116+10*abs(j),-62,2)])
    if idx in (2,3,4,5,7):
        legs = {2:(370,587,731,85,45),3:(966,591,730,94,42),4:(1557,582,733,102,45),
                5:(271,528,650,95,40),7:(1348,551,655,82,38)}
        x,y,sole,stance,r = legs[idx]
        for s in [-1,1]:
            h = x+s*stance
            rail([(x+s*stance*.7,y,-8,1.21*r),(h,y+(sole-y)*.52,-19,r*.95),(h,sole-19,3,r*.91),(h+10*s,sole-12,39,r*.8)])
            for j in [-1,0,1]:
                k = h+11*s+j*r*.83
                rail([(h+10*s,sole-22,18,22),(k,sole-12,47-abs(j)*7,r*.55),(k+5*j,sole+4,69-abs(j)*10,r*.32)])


# Bone order is shared with CompanionRig. The palette stores the strongest four
# influences on each vertex, including the groom, with integer weights summing to 255.
# SceneKit and the authoring scene share the same rest pivots and performance.
BONES = ('Pelvis','Chest','Look','Upper.L','Upper.R','Elbow.L','Elbow.R',
         'Wrist.L','Wrist.R','Tail','Tip','Crest','Thigh.L','Thigh.R',
         'Shin.L','Shin.R','Foot.L','Foot.R')
PARENTS = [-1,0,1,1,1,3,4,5,6,0,9,2,0,0,12,13,14,15]
# Shoulder, humeral hinge, carpus, digit axis. Positions are drawn on each
# sculpt in its actual resting pose. Echo's arms drive the wing spars.
ARM = {
 1:[[(393,754,1),(305,858,58),(345,822,121),(396,792,150)],
    [(626,772,-15),(690,919,6),(691,995,39),(663,1084,75)]],
 2:[[(289,437,1),(203,452,19),(167,409,43),(129,350,56)],
    [(449,447,0),(504,513,23),(527,565,50),(528,604,70)]],
 3:[[(871,427,8),(776,414,49),(741,347,77),(760,297,84)],
    [(1063,431,6),(1113,491,16),(1145,510,35),(1210,512,53)]],
 4:[[(1492,429,2),(1424,434,42),(1384,416,69),(1327,395,97)],
    [(1647,431,0),(1708,505,10),(1711,536,30),(1689,550,45)]],
 5:[[(209,393,0),(114,432,16),(142,475,44),(169,493,55)],
    [(358,393,5),(397,470,12),(408,521,24),(404,568,41)]],
 6:[[(695,413,0),(670,453,19),(644,469,28),(614,481,38)],
    [(950,422,-1),(981,395,9),(1005,368,20),(1040,330,25)]],
 7:[[(1262,413,0),(1208,451,21),(1234,446,51),(1278,436,78)],
    [(1422,410,0),(1484,453,1),(1476,491,10),(1456,527,20)]],
 8:[[(1832,373,-32),(1749,289,-54),(1656,320,-42),(1587,421,-35)],
    [(1978,373,-32),(2061,289,-54),(2154,320,-42),(2223,421,-35)]]
}


def pivots():
    arms = coordinates(ARM[idx])
    ankle = [0,46,36,39,43,46,35,40,15][idx]
    return np.array([(0,-85,-6),(0,-51,-3),(0,-4,0),*arms[:,0],*arms[:,1],*arms[:,2],
                     (24,-91,-25),(73,-72,-30),(0,87,3),(-ankle*.77,-82,-5),(ankle*.77,-82,-5),
                     (-ankle,-111,1),(ankle,-111,1),(-ankle,-136,2),(ankle,-136,2)])


def limb_weights(p,arm,tail,head):
    # Blend the bends by distance along three individual rest-pose curves,
    # rather than a horizontal cut through both sides of the costume.
    x,y,z = p.T
    w = np.zeros((len(p),len(BONES)))
    crest = fade(y,86,124)*fade(abs(x),80,42)
    if idx in (3,6):
        crest *= .12
    w[:,11] = head*crest
    w[:,2] = head-w[:,11]
    w[:,10] = tail*fade(x,54,91)
    w[:,9] = tail-w[:,10]
    trunk = np.maximum(0,1-head-arm-tail)
    w[:,1] = trunk*fade(y,-77,-19)
    thigh = fade(y,-81,-110) if idx not in (6,8) else np.zeros(len(p))
    thigh *= fade(abs(x),5,26)*fade(abs(x),76,54)
    if idx==7:
        thigh *= 1-fade(-x,34,55)*fade(y,-126,-105)
    if idx in (1,2,4,5):
        thigh *= 1-fade(x,43,65)*fade(-z,1,17)
    w[:,0] = (trunk-w[:,1])*(1-thigh)
    for side,joints in enumerate(coordinates(ARM[idx])):
        mask = x<0 if side==0 else x>=0
        best = np.full(len(p),np.inf)
        path = np.zeros(len(p))
        for part,(a,b) in enumerate(zip(joints,joints[1:])):
            d = b-a
            t = np.clip(((p-a)*d).sum(1)/np.dot(d,d),0,1)
            dist = np.square(p-a-t[:,None]*d).sum(1)
            use = dist<best
            best[use] = dist[use]
            path[use] = part+t[use]
        if idx==8:
            path = np.interp(abs(x),[25,72,115,142],[0,1,2,3])
        hand = fade(path,1.56,2.37)
        elbow = fade(path,.54,1.50)
        w[:,3+side] = mask*arm*(1-elbow)
        w[:,5+side] = mask*arm*(elbow-hand)
        w[:,7+side] = mask*arm*hand
        leg = thigh*mask*trunk
        shin = fade(y,-97,-119)
        foot = fade(y,-119,-138)
        w[:,12+side] = leg*(1-shin)
        w[:,14+side] = leg*(shin-foot)
        w[:,16+side] = leg*foot
    return w


# The upper and lower eyelids follow the actual depth of each eye socket.
# Values describe inner/outer endpoints, aperture and slant in plate pixels.
LENSES = {
    1:[(437,516,49,43,45,11),(637,518,50,43,45,-11)],
    2:[(290,270,34,31,31,0),(454,270,34,31,31,0)],
    3:[(903,275,38,37,35,2),(1058,258,39,36,36,-2)],
    4:[(1498,261,35,33,32,1),(1634,254,37,33,33,-2)],
    5:[(214,223,27,15,19,4),(351,223,27,15,19,-4)],
    6:[(765,302,29,38,38,2),(895,299,28,37,37,-2)],
    7:[(1340,253,65,53,54,0)],
    8:[(1846,246,37,26,31,9),(1965,246,37,26,31,-9)]
}
# Small swatches of nearby brow fur, tinted lenses or fabric.
SWATCH = {1:(530,438,27,26),2:(372,243,24,13),3:(974,219,34,18),4:(1600,232,15,19),
          5:(216,199,12,7),6:(829,283,26,29),7:(1341,185,20,7),8:(1907,216,18,23)}


def eyelids(p,f):
    tree = BVHTree.FromPolygons(p.tolist(),f.tolist(),all_triangles=True)
    size = Image.open(RES/'companions'/f'coat_{atlas}.png').size
    a,b,sw,sh = SWATCH[idx]
    s = np.linspace(-1,1,35)[None,:]
    # The extra two rows create a solid fine lash line at the meeting edge.
    t = np.r_[np.linspace(0,.88,10),.93,.965,.99,1.][:,None]
    arc = np.sqrt(1-s*s)
    result = []
    for factor in [0,.50,1.]:
        positions,uvs,colors,triangles = [],[],[],[]
        count = 0
        for h,k,rx,up,down,slope in LENSES[idx]:
            for upper in [True,False]:
                edge = k+slope*s+(-up if upper else down)*arc
                closed = k+slope*s*.23+arc*(down*.19-2.1*s*s)
                u = h+rx*s+0*t
                v = edge+(closed-edge)*t*factor
                pos = coordinates(vec(u,v,0)).reshape(-1,3)
                for vertex in pos:
                    hit = tree.ray_cast((vertex[0],vertex[1],180),(0,0,-1))[0]
                    assert hit is not None, (idx,h,k,vertex)
                    vertex[2] = hit.z+(.95 if upper else .67)+factor*.29
                rgb = np.zeros((*v.shape,3))+255
                rgb *= (.94+.06*np.cos(t*3.14))[...,None]
                rgb *= 1-(.94 if upper else .56)*fade(t,.89,.975)[...,None]
                rgb *= 1-.10*abs(s)[...,None]
                if idx==5:
                    rgb *= .50
                uv = vec(a+sw*s+0*t,b+sh*(t-.5),0)[...,:2]/size
                uvs.append(uv.reshape(-1,2))
                colors.append(rgb.reshape(-1,3))
                positions.append(pos)
                q = grid(v[...,None],False)
                triangles.extend([q[:,[0,1,2]]+count,q[:,[0,2,3]]+count])
                count += len(pos)
        q = np.vstack(positions)
        result.append((q,np.vstack(triangles),np.tile([0,0,1],(count,1)),np.vstack(uvs),np.vstack(colors)))
    return result


# A short deterministic performance library. Matrices are exported in model
# space so the phone only interpolates neighbouring samples at display time.
CLIPS = [('breathe',1.94),('greet',1.58),('hop',1.08),('signature',1.57),
         ('turn',1.),('blink',.24),('arrive',.78)]


def perform(clip,t,rest):
    from math import sin,cos,pi
    from scipy.spatial.transform import Rotation
    def ramp(a,b):
        q = max(0,min(1,(t-a)/(b-a)))
        return q*q*(3-2*q)
    def beat(a,b,c,d):
        return ramp(a,b)*(1-ramp(c,d))
    def bell(a,b,c):
        return beat(a,b,b,c)
    def shut(center,duration):
        u = (t-center)/duration
        q = max(0,min(1,(u+.41)/.36)) if u<0 else max(0,min(1,(.59-u)/.53))
        return q*q*(3-2*q)
    move = np.zeros_like(rest)
    angle = np.zeros_like(rest)
    scale3 = np.ones_like(rest)
    eyes = jump = bend = shift = twist = dip = roll = look = 0.
    wing = idx==8
    afloat = idx in (6,8)
    hand = 0 if idx in (2,4) else 1
    sign = -1 if hand==0 else 1
    breathe = sin(pi*t)**2
    # Each pair moves along different time curves. The elbow and wrist
    # reach their extremes after the shoulder starts settling.
    if clip=='turn':
        u = 2*t-1
        look,twist,shift = .285*u,.174*u,3.8*u
        roll = -.064*u
        angle[3:5,0] = [-.12*u,.12*u]
        angle[5:7,1] = .16*u
        angle[10,2] = -.21*u
        angle[11,2] = .13*u
        breathe = 0
    elif clip=='blink':
        eyes = shut(.5,.98)
        breathe = 0
    elif clip=='breathe':
        eyes = shut(.53,.121)
        dip = .033*bell(.42,.52,.69)-.024*breathe
        look = .055*bell(.08,.3,.88)
        angle[5:7,0] = -.041*breathe
        angle[9,1] = .15*breathe
        angle[10,2] = .20*bell(.23,.63,1)
        if afloat:
            jump = 7*breathe
    elif clip in ('hop','arrive'):
        arrive = clip=='arrive'
        # Ballistic flight between take-off and contact, with ankle, knee
        # and hip flexion before take-off and again on landing.
        a = 0 if arrive else .255
        b = .61 if arrive else .692
        flight = max(0,min(1,(t-a)/(b-a)))
        parabola = 4*flight*(1-flight)
        jump = (18 if arrive else 23)*parabola
        crouch = 0 if arrive else bell(0,.149,a)
        compress = bell(b,b+.078,b+.23)
        bend = 7.2*crouch+6.0*compress
        dip = .126*crouch-.09*parabola+.134*bell(b-.025,b+.12,1)
        eyes = max(shut(b+.04,.206),0 if arrive else shut(.13,.18))
        for side,s in enumerate([-1,1]):
            angle[3+side,2] = s*(.26*parabola-.09*crouch)
            angle[5+side,0] = -.35*parabola+.13*compress
            angle[7+side,2] = -.22*s*bell(a+.11,b-.07,b+.11)
            angle[12+side,0] = -.22*parabola
            angle[14+side,0] = .48*parabola
            angle[16+side,0] = .17*parabola
        angle[11,2] = .19*bell(b-.08,b+.07,1)
        angle[10,0] = -.31*bell(a+.07,(a+b)*.5,b+.1)
    elif clip=='greet':
        prep = bell(0,.117,.26)
        raise_arm = beat(.096,.33,.686,.905)
        fore = beat(.157,.382,.705,.95)
        salute = beat(.209,.404,.749,.988)
        wag = sin(2*pi*(t-.32)*4.45)*beat(.268,.423,.692,.844)
        follow = sin(2*pi*(t-.36)*4.45)*beat(.316,.447,.704,.874)
        eyes = shut(.178,.14)
        shift = sign*(-3*prep+4.6*raise_arm)
        twist = sign*(.10*prep-.15*raise_arm)
        bend = 4.6*prep+2.9*bell(.783,.887,1)
        dip = .089*prep-.048*fore+.062*bell(.718,.824,1)
        roll = -sign*.096*beat(.11,.4,.59,.964)
        look = sign*.13*beat(.163,.382,.703,.945)
        # For the two already raised paws, make the palm approach the
        # camera. For the resting paws bend the elbow out of the image plane.
        reach = [0,.34,.066,.31,.16,.24,.10,.14,.13][idx]
        flex = [0,.48,.19,.46,.17,.50,.19,.42,.16][idx]
        angle[3+hand] = [-.16*raise_arm,-sign*.18*raise_arm,sign*(reach*raise_arm-.07*prep)]
        angle[5+hand] = [-flex*fore-.071*wag,-sign*.19*fore,sign*(.24*fore+.136*wag)]
        angle[7+hand] = [.21*salute+.16*follow,-sign*.30*follow,sign*(.13*salute+.34*follow)]
        angle[3+(1-hand),2] = -sign*.057*fore
        angle[10,2] = .17*bell(.17,.59,.983)
        angle[11,2] = -.104*bell(.26,.47,.82)
        if afloat:
            jump = 9*fore
    elif clip=='signature':
        a = bell(0,.236,.55)
        b = bell(.31,.57,.85)
        c = bell(.58,.76,1)
        eyes = shut(.69,.14)
        if idx==1:  # a chin lift, tug of the lapel and a tail flick
            look,roll,dip = .14*a-.135*b,-.098*b,.08*a-.122*b+.066*c
            angle[5,0],angle[7,1] = -.19*b,.26*b
            angle[9,2],angle[10,2] = .105*a-.082*b,.21*b-.16*c
            angle[11,2] = .134*c
        elif idx==2:
            dip,roll = .097*a-.091*b+.081*c,-.107*b
            angle[5,1],angle[7,2] = .34*b,.25*a-.30*b+.23*c
            angle[9,2],angle[10,2] = .15*b,.29*c
        elif idx==3:
            dip,roll,twist = .153*(a+b+c),.09*a-.11*b+.06*c,.115*(a-b)
            bend = 4*(a+b+c)
            angle[6,0] = -.32*(a+b)
            angle[8,2] = .33*(a-b+c)
            angle[5,2] = .08*(a-b)
        elif idx==4:
            twist,look,dip = -.167*a+.13*b,.133*a-.18*b,.11*b
            angle[5,1],angle[7,0] = .24*a,.32*b
            angle[9,1],angle[10,2] = .25*(a-b),.26*(b-c)
        elif idx==5:
            shift,twist,roll = 5*(a-b),.15*(b-a),.143*b
            dip = .134*a-.124*b
            angle[6,0],angle[8,2] = -.39*b,.37*c
        elif idx==6:
            jump,look,roll = 16*breathe,.2*(a-b),.14*b
            angle[5,2],angle[6,2] = -.28*a,.36*b
            angle[7,1],angle[8,1] = .48*b,-.4*c
        elif idx==7:
            roll,dip,look = .163*a,.17*b,-.139*a+.103*c
            eyes = max(shut(.25,.161),shut(.53,.156))
            angle[5,2],angle[8,0] = .085*b,.31*c
        else:
            jump,roll,look = 19*breathe,.08*b,.13*(a-b)
    if wing and clip not in ('blink','turn'):
        for side,s in enumerate([-1,1]):
            for j,lag in enumerate([0,.053,.105]):
                angle[3+2*j+side] = [0,s*.33*sin(5*pi*(t-lag))*breathe,
                                    s*(.135+.09*sin(5*pi*(t-lag)))*breathe]
    if idx==3:
        angle[[3,5,7]] *= .33
    if idx in (1,5,7):
        angle[3] *= .48
    if idx in (2,4):
        angle[4] *= .57
    # Foot contacts are locked in world space. Re-solve the two leg
    # segments for each pelvis position, preserving the knee's bend plane.
    move[0] = (shift, jump-bend, .22*bend)
    angle[1] = [.007*breathe,twist,.012*shift]
    scale3[1] += [.014*breathe,.018*breathe,.027*breathe]
    angle[2] = [dip,look,roll]
    frames = []
    for i,parent in enumerate(PARENTS):
        local = np.eye(4)
        local[:3,:3] = Rotation.from_euler('xyz',angle[i]).as_matrix()@np.diag(scale3[i])
        local[:3,3] = rest[i]-local[:3,:3]@rest[i]+move[i]
        frames.append(frames[parent]@local if parent>=0 else local)
    if not afloat and jump<=.001:
        for side in [0,1]:
            hip,knee,ankle = rest[[12+side,14+side,16+side]]
            newhip = hip+move[0]
            axis = ankle-newhip
            length = np.linalg.norm(axis)
            axis /= length
            l1,l2 = np.linalg.norm(knee-hip),np.linalg.norm(ankle-knee)
            proj = (l1*l1-l2*l2+length*length)/(2*length)
            forward = knee-hip-np.dot(knee-hip,unit(ankle-hip))*unit(ankle-hip)
            heading = unit(forward-axis*np.dot(forward,axis))
            next_knee = newhip+proj*axis+heading*np.sqrt(max(l1*l1-proj*proj,0))
            for bone,o,end,start,finish in [(12+side,hip,knee,newhip,next_knee),
                                            (14+side,knee,ankle,next_knee,ankle)]:
                source = unit(end-o)
                target = unit(finish-start)
                cross = np.cross(source,target)
                r = Rotation.from_quat([*cross,1+np.dot(source,target)]).as_matrix()
                frames[bone][:3,:3] = r
                frames[bone][:3,3] = start-r@o
            frames[16+side] = np.eye(4)
    return np.array(frames),eyes


def performances():
    rest = pivots()
    tracks = []
    samples = [int(np.ceil(length*48))+1 for _,length in CLIPS]
    for count,(clip,_) in zip(samples,CLIPS):
        for t in np.linspace(0,1,count):
            matrix,shut = perform(clip,t,rest)
            tracks.extend([np.array([[shut,0,0,0]]),matrix[:,:3].reshape(-1,4)])
    data = np.vstack([[len(BONES),*samples[:3]],samples[3:],*tracks]).astype('<f4')
    assert np.isfinite(data).all()
    return data.tobytes()

def paint_weights(p):
    x,y,z = p.T
    u,v = x/scale+cx, cy-y/scale
    neck = [0,698,403,407,401,349,397,379,349][idx]
    head = fade(v, neck+28/scale,neck-15/scale)
    # The outstretched fingers can be higher than the chin.
    margin = [0,185,141,139,134,110,141,108,93][idx]
    out = fade(abs(u-cx),margin*.65,margin*1.15)
    cutoff = [0,1104,623,587,576,580,486,541,451][idx]
    arm = out*fade(v,neck-32/scale,neck+7/scale)*fade(v,cutoff+20/scale,cutoff-8/scale)*fade(z,-18,9)
    if idx in (2,3,4,6):
        reach = fade(cx-u,163,216) if idx != 6 else fade(u-cx,139,178)
        arm = np.maximum(arm, reach*fade(z,0,23)*fade(v,neck-58/scale,neck-22/scale)*fade(v,cutoff,cutoff-15/scale))
    if idx == 1:
        arm = np.maximum(arm,fade(cx-u,87,164)*fade(z,14,32)*fade(v,688,787)*fade(v,934,822))
        # The cuff, thumb and palm sit in front of the jacket.
        cuff = fade(u,605,662)*fade(v,746,908)*fade(v,1115,1061)*fade(z,-8,15)
        arm = np.maximum(arm,cuff)
    if idx == 2:
        fingers = fade(cx-u,124,164)*fade(v,290,328)*fade(v,505,435)*fade(z,-2,10)
        arm = np.maximum(arm,fingers)
    if idx == 4:
        arm *= np.where(x<0,fade(v,530,465),1)
    if idx == 7:
        arm *= fade(v,507,453)
    tail = fade(x,22,72)*fade(y,-16,-77)*fade(z,-2,-24) if idx in (1,2,3,4,5) else 0*x
    if idx == 8:
        wing = fade(abs(x),40,92)*fade(z,4,-8)*fade(y,32,10)
        arm = np.maximum(wing,arm*.29)
    head = head*(1-arm)*(1-tail)
    arm *= (1-tail)
    return limb_weights(p,arm,tail,head)

def wings():
    """Loft Echo's pleated membranes around the metacarpal ridges."""
    top = [(1583,441),(1596,386),(1634,332),(1690,297),(1745,278),(1793,345),(1888,363)]
    bottom = [(1583,443),(1626,410),(1660,432),(1691,494),(1700,456),(1728,437),
              (1777,477),(1785,450),(1813,426),(1888,420)]
    t = np.linspace(0,1,32)[:,None]
    x = np.linspace(1583,1888,104)[None,:]
    y0,y1 = (PchipInterpolator(*zip(*points))(x) for points in (top,bottom))
    y = y0*(1-t)+y1*t
    z = -59+23*((x-1720)/138)**2+13*np.sin(t*pi)
    for tip in [1583,1691,1777]:
        z += 13*np.exp(-((x-tip*t-1745*(1-t))/8)**2)
    for side in [-1,1]:
        p = coordinates(vec(1905+side*(1905-x),y,z))
        n = unit(np.cross(np.gradient(p,axis=0),np.gradient(p,axis=1)))*(-side)
        f = grid(p,False)
        f = np.vstack([f[:,[0,1,2]],f[:,[0,2,3]]])
        # A separate inner and outer skin joined along the scalloped rim.
        # Offset in depth, not along the high-curvature finger normals.
        f = f if side>0 else f[:,::-1]
        p,n = p.reshape(-1,3),n.reshape(-1,3)
        a,b = f.ravel(),f[:,[1,2,0]].ravel()
        _,counts = np.unique(np.minimum(a,b)*len(p)+np.maximum(a,b),return_inverse=True)
        boundary = np.bincount(counts)[counts]==1
        a,b = a[boundary],b[boundary]
        wall = np.vstack([vec(b,a,a+len(p)),vec(b,a+len(p),b+len(p))])
        faces = np.vstack([f,len(p)+f[:,::-1],wall])
        thickness = (2.1+2.2*(1-t)*np.ones_like(x)).reshape(-1)
        inner = p.copy()
        inner[:,2] -= thickness
        yield np.vstack([p,inner]),faces,np.vstack([n,-n])


def projection(p,f,n):
    # Only the foremost surfaces can receive the face. Determine occlusion in
    # the bind pose, never per frame. Pull fringe UVs into the coat for mipmaps.
    from scipy.ndimage import binary_closing, binary_fill_holes, distance_transform_edt
    im = np.asarray(Image.open(RES/'companions'/f'coat_{atlas}.png').convert('RGB'))
    h,w = im.shape[:2]
    r,g,b = im.astype(np.int16).transpose(2,0,1)
    if idx == 1:
        backdrop = (r>157)&(b>176)&(b>g+11)&(b+6>r)
    else:
        backdrop = (r>215)&(g>200)&(b>190)&(r-b>7)&(r-b<41)&(r>=g)&(g>=b)
        if idx==6:
            backdrop &= (r>242)&(r-b>=16)
            backdrop &= ~((abs(np.arange(w)-820)<135)&(np.arange(h)[:,None]<558))
    # Bright eye glints, teeth and clothing are inside the silhouette.
    # Riff's backlit shoulder needs an inset so it won't stretch a bright
    # rim along the full depth of the arm when the shoulder turns.
    if idx==1:
        backdrop |= (r>162)&(g>144)&(b>140)&(np.arange(h)[:,None]>660)
    mask = binary_fill_holes(binary_closing(~backdrop,iterations=3))
    valid = distance_transform_edt(mask) > (12 if idx==1 else 3)
    _, (row,col) = distance_transform_edt(~valid,return_indices=True)
    u,v = p[:,0]/scale+cx, cy-p[:,1]/scale
    i,j = np.clip(v.astype(int),0,h-1),np.clip(u.astype(int),0,w-1)
    u = np.where(valid[i,j],u,col[i,j]+.5)
    v = np.where(valid[i,j],v,row[i,j]+.5)
    target = np.stack([u/w,v/h],axis=-1)
    tree = BVHTree.FromPolygons(p.tolist(),f.tolist(),all_triangles=True)
    def visible(x,y,z):
        hit = tree.ray_cast((x,y,280),(0,0,-1))[0]
        return hit is None or hit.z-z<2.8
    seen = np.array([visible(*pt) for pt in p]) & (n[:,2]>.08)
    # Avoid baking a vertical strip of face colour into the crown or soles.
    seen &= (n[:,2]>.25+.16*abs(n[:,1])) | (abs(n[:,1])<.62)
    seen &= (p[:,1]>-95) | (n[:,2]>.28)
    seen &= (p[:,2]>7) | (n[:,2]>.46)
    if idx in (1,3,4,5,7):
        seen &= (p[:,2]>18) | (p[:,1]>-5) | (n[:,2]>.45)
    if idx==8:
        seen |= (abs(p[:,0])>53)&(p[:,1]<24)&(n[:,2]>.05)
    if idx==6:
        seen &= (p[:,1]<50) | (p[:,2]>19)
        seen &= (p[:,1]<21) | (p[:,2]>30) | (abs(p[:,0])<59)
    if idx in (1,3,4,5,7):
        # Suppress grazing projection of the bright belly onto the flanks.
        seen &= (p[:,1]>-7) | (n[:,2]>.19) | (p[:,2]>20)
    # Never project a silhouette across the crease of an occluded surface.
    # A discontinuous UV jump shows up as another face or a pale streak in profile.
    uv_pixels = np.stack([u,v],axis=-1)
    jump = np.linalg.norm(uv_pixels[f]-uv_pixels[f[:,[1,2,0]]],axis=-1)
    edge = np.linalg.norm(p[f]-p[f[:,[1,2,0]]],axis=-1)/scale
    tex = (seen[f].sum(axis=-1)>=2) & np.all(jump < edge*1.8 + 4,axis=1)
    sample = im[v.astype(int),u.astype(int)].astype(float)
    return target,tex,sample


def round_sections(p,f):
    # Add real volume in depth rather than widening the image plane. Each
    # character has independent occiput, rib cage and paw proportions.
    x,y,z = p.T
    skull,rib,paw = [(0,0,0),(.28,.32,.17),(.16,.23,.12),(.18,.21,.19),
                     (.25,.35,.18),(.20,.28,.14),(.09,.12,.08),(.23,.32,.18),(.21,.24,.12)][idx]
    neck = fade(y,-21,24)
    pelvis = fade(y,-118,-73)
    core = fade(abs(x),93,46)
    gain = (skull*neck+(1-neck)*(rib*pelvis+paw*(1-pelvis)))*(.36+.64*core)
    # Carry more of the new volume behind the ears, so a raised paw can
    # still pass in front of the chest and lids can close on the socket.
    z0 = -6*(1-neck)
    depth = z0+(z-z0)*(1+gain*(.49+.76*fade(z,17,-25)))
    if idx==8:
        depth = z+(depth-z)*fade(abs(x),75,43)
    p = vec(x,y,depth)
    normal = unit(np.cross(p[f[:,1]]-p[f[:,0]],p[f[:,2]]-p[f[:,0]]))
    ns = np.zeros_like(p)
    for j in range(3):
        np.add.at(ns,f[:,j],normal)
    return p,unit(ns)


def dye(p,n,sample,f,front,adjacency,degree):
    x,y,z = p.T
    dyes = ['','453e43','72bdae','4384cc','da554a','995cb3','faf5f1','64ab6d','403957']
    c = rgb(dyes[idx])+np.zeros_like(p)
    if idx in (1,7):
        c = lerp(c,'343139' if idx==1 else '554033',fade(y,1,-11)*fade(y,-104,-82)*fade(abs(x),63,41))
    if idx==1:
        c = lerp(c,'b5d72e',fade(y,100,117)*fade(abs(x),25,14))
    if idx==3:
        c = lerp(c,'262534',np.maximum(fade(y,109,128),fade(abs(x),53,64)*fade(y,6,27)))
    if idx==6:
        theta = np.arctan2(x+4,z)
        check = (np.floor(theta*9/pi+.45)+np.floor((y-48)/22))%2
        knit = .94+.08*np.cos(82*theta+np.sin(y*.82))
        brim_y = y+fade(z,-39,53)*fade(abs(x),54,75)*19
        c = lerp(c,lerp('282429','f2e6d8',check)*knit[:,None],fade(brim_y,43,51))
    if idx==8:
        # Finger ridges stand proud of the translucent-looking inner wing.
        rib = fade(p[:,2],-24,-30)
        c = lerp(c,'ad649b',fade(abs(x),48,70)*fade(y,23,2)*(.6+.4*rib))
    # Wrap material cues around the volume independently of the camera.
    # No facial detail can be copied onto a rear-facing vertex.
    az = np.arctan2(x,z)
    if idx==2:
        strap = fade(y,33,41)*fade(y,63,55)
        c = lerp(c,'cb3576',strap*.87)
    if idx==4:
        c = lerp(c,'22888f',fade(y,-33,-25)*fade(y,-6,-14)*fade(abs(x),59,37))
        c = lerp(c,'302430',fade(y,94-29*fade(z,-42,15),115-32*fade(z,-42,15))*fade(abs(x),49,25))
    if idx in (1,5,8):
        c = lerp(c,'302934',fade(y,-21,-16)*fade(y,-2,-8)*fade(abs(x),52,35))
    if idx==7:
        c = lerp(c,'594332',fade(y,68,75)*fade(y,91,84))
        band = fade(abs(y+.65*x+50),10,5)*fade(abs(x),53,35)
        c = lerp(c,'8d6640',band*fade(y,-103,-87))
    grain = np.sin(az*113+y*.3+np.sin(y*.57))*np.sin(y*2.1+np.cos(az*26))
    c = c*(1+.037*grain[:,None])
    # Continue the border colours over the actual mesh, never across the
    # space between an arm and the torso. Diffuse only from the visible seam.
    border = np.zeros(len(p),bool)
    border[f[front].ravel()] = True
    under = np.zeros(len(p),bool)
    under[f[~front].ravel()] = True
    border &= under
    # Desaturate isolated highlights exactly where the head turns away.
    # Fade out the grazing projection before extending the seam into the coat.
    grazing = fade(n[:,2],.42,.04)*fade(z,42,6)
    if idx==8:
        grazing *= fade(abs(x),62,40)
    sample[border] = lerp(sample,c,.25*grazing)[border]
    dye = c.copy()
    dye[border] = sample[border]
    for _ in range(25):
        dye = .95*(adjacency@dye)/degree+.05*c
        dye[border] = sample[border]
    if idx==6:
        dye = lerp(dye,c,fade(z,26,9)*fade(y,41,54))
    if idx in (2,7):
        tip = fade(np.hypot(x*.95,y-50),72,86)*fade(y,0,40)
        if idx==7:
            tip = np.maximum(tip,fade(-z,82,94)*fade(y,5,25))
        dye = lerp(dye,'c7f5df' if idx==2 else 'ff839d',tip*.83)
    if idx==3:
        dye = lerp(dye,'376fb4',fade(y,92,112)*fade(z,-4,6)*fade(abs(x),59,34))
    if idx in (1,3,4,5,7,8):
        wave = np.sin(az*33+np.sin(.083*y)*2+z*.038)
        dye *= (1+.034*wave+.043*grain)[:,None]
    return dye


def occlusion(p,f,n,adjacency,degree):
    """Bake short-range self-shadowing in bind space, including under the tail."""
    tree = BVHTree.FromPolygons(p.tolist(),f.tolist(),all_triangles=True)
    totals = np.zeros(len(p))
    origin = p+.48*n
    for k in range(24):
        y = (k+.5)/12-1
        d = (1-y*y)**.5
        direction = np.array([np.cos(k*2.39996)*d,y,np.sin(k*2.39996)*d])
        intensity = n@direction
        take = np.flatnonzero(intensity>.05)
        cast = tree.ray_cast
        distances = np.fromiter((cast(pt,direction,38)[3] or 38 for pt in origin[take]),float)
        totals[take] += intensity[take]*(1-distances/38)
    for _ in range(3):
        totals = .35*totals+.65*(adjacency@totals)/degree[:,0]
    return (1-np.minimum(.39,.092*totals))[:,None]


def fittings(p,f,weights):
    """Solid, bone-weighted costume trim. Trace the finished sculpt, including
    its asymmetry, so that each fitting stays seated when the animal turns."""
    from scipy.spatial import cKDTree
    tree = BVHTree.FromPolygons(p.tolist(),f.tolist(),all_triangles=True)
    near = cKDTree(p)
    verts,faces,normals,colors,skin = [],[],[],[],[]
    def collect(q,tri,ns,c,points):
        faces.append(tri+sum(len(part) for part in verts))
        verts.append(q)
        normals.append(ns)
        colors.append(rgb(c)+np.zeros_like(q))
        dist,nb = near.query(points,k=4)
        influence = (dist+.3)**-2
        local = np.einsum('ij,ijk->ik',influence,weights[nb])/influence.sum(axis=1,keepdims=True)
        skin.append(local if len(local)==len(q) else np.repeat(local,len(q),axis=0))

    def shell(rings,first,last):
        # Shared pole vertices prevent coincident open seams on the end caps.
        a = np.arange(rings.shape[1])
        b = np.roll(a,-1)
        q = np.vstack([rings.reshape(-1,3),first,last])
        g = grid(rings)
        start = vec(b,a,len(q)-2)
        end = vec(a,b,len(q)-1)+[rings.size//3-len(a),rings.size//3-len(a),0]
        return q,np.vstack([g[:,[0,1,2]],g[:,[0,2,3]],start,end])

    def back(x,y):
        pt = tree.ray_cast((x,y,-260),(0,0,1))[0]
        if pt is None:
            raise ValueError((idx,x,y))
        return np.array(pt)

    def jewel(point,radii,c):
        t = np.arange(12)[None,:]*(pi/6)
        lat = np.linspace(-pi/2,pi/2,9)[1:-1,None]
        rings = vec(np.cos(t)*np.cos(lat),np.sin(t)*np.cos(lat),np.sin(lat))
        q,tri = shell(rings,[0,0,-1],[0,0,1])
        ns = unit(q/radii)
        tint = rgb(c)*(.84+.18*np.abs(ns[:,2:])+.09*ns[:,1:2])
        collect(point+q*radii,tri,ns,tint,point[None,:])

    def stud(x,y,c='dfc69c',r=2.6,lift=1.8):
        jewel(back(x,y)-[0,0,lift],np.array([r,r,r*.95]),c)

    def piping(xy,c,r=1.6,lift=.6,flat=1.):
        samples = np.asarray(xy,dtype=float)
        total = np.r_[0,np.cumsum(np.linalg.norm(np.diff(samples,axis=0),axis=1))]
        along = np.unique(np.r_[total,np.linspace(0,total[-1],int(total[-1]/1.65)+3)])
        along = along[np.r_[True,np.diff(along)>.23]]
        stations = PchipInterpolator(total,samples)(along)
        center = np.array([back(*a) for a in stations])
        # Smooth the depth only. Small ridges and folds should not kink a strap.
        for _ in range(3):
            center[1:-1,2] = .25*(center[:-2,2]+2*center[1:-1,2]+center[2:,2])
        trim(center,center-[0,0,lift],c,r,flat,[0,0,1])

    def band(y,drop,c,width,depth,lift,extent=1.94):
        # Look outward from inside the neck. A view-facing cast would
        # accidentally attach the ends to a raised hand, a spine or an ear.
        angle = np.linspace(-extent,extent,120)
        h = y-drop*np.cos(angle)
        rays = vec(np.sin(angle),0,-np.cos(angle))
        base = vec(-5 if idx in (1,4) else 0,h,-6 if y<0 else 0)
        r = np.array([tree.ray_cast(a,d)[3] for a,d in zip(base,rays)])
        # The shoulder and arm are fused at the neck. Limit the radial
        # distance to the measured collar section, keeping the band off paws.
        if idx in (4,5):
            side,back = {4:(45,60),5:(46,67)}[idx]
            envelope = 1/np.hypot(np.sin(angle)/side,np.cos(angle)/back)
            r = np.minimum(r,envelope)
        if idx==7:
            # Keep the original brass buckle clear of the dorsal spine.
            r = np.minimum(r,68)
        for _ in range(8):
            r = np.convolve(np.pad(r,2,mode='edge'),[.09,.15,.52,.15,.09],mode='valid')
        center = base+np.multiply(rays,r[:,None])
        # Disappear inside the sculpt at the border of the painted front.
        offset = lift-(depth+lift+3)*fade(abs(angle),extent-.26,extent)
        path = center+rays*offset[:,None]
        trim(center,path,c,width,depth/width,rays)

    def trim(center,path,c,r,flat,axis):
        tangent = unit(np.gradient(path,axis=0))
        u = unit(np.cross(tangent,axis))
        v = unit(np.cross(tangent,u))
        a = np.arange(10)[None,:,None]*pi/5
        radial = np.cos(a)*u[:,None,:]+flat*np.sin(a)*v[:,None,:]
        rings = path[:,None,:]+r*radial
        q,tri = shell(rings,path[0]-r*.38*tangent[0],path[-1]+r*.38*tangent[-1])
        ns = np.vstack([unit(np.cos(a)*u[:,None,:]+np.sin(a)*v[:,None,:]/flat).reshape(-1,3),
                        -tangent[0],tangent[-1]])
        tint = rgb(c)*(.84+.2*np.abs(ns[:,2:])+.12*ns[:,1:2])
        collect(q,tri,ns,tint,np.vstack([np.repeat(center,10,axis=0),center[[0,-1]]]))

    if idx!=6:
        # Individual pads sit on the actual plantar and toe surfaces.
        for sign in (-1,1):
            sole = p[(p[:,0]*sign>0)&(p[:,1]<p[:,1].min()+13)]
            x = sole[:,0].mean()
            size = [0,.76,1,1,1,1,0,1,.42][idx]
            hue = ['','866269','e9ca99','293d74','763c37','693974','','513d3a','9465a0'][idx]
            for j in (0,-1,1,2):
                h = x+(0 if j==2 else j*10.3*size)
                k = (5 if j==2 else 22-abs(j)*3)*size
                point = tree.ray_cast((h,-220,k),(0,1,0))[0]
                if point is None or point.y>-100:
                    continue
                r = [10.7,2.55,8.6] if j==2 else [4.1,2.45,5.1]
                jewel(np.array(point)+[0,.88*size,0],np.array(r)*size,hue)
    if idx==1:
        band(-10,11,'594b4d',4.3,3.7,.6,1.7)
        piping([(-36,-18),(-9,-27),(26,-18)],'9d8781',.84,1)
        for x in (-30,-17,-5,7,19):
            stud(x,-20+(x+5)**2*.009,'dbccc4',2.25,4.1)
        for s in (-1,1):
            piping([(-7+26*s,-25),(-7+22*s,-38),(-7+24*s,-62)],'675659',1.5)
        for a,b in [((-11,-29),(1,-44)),((1,-44),(-11,-43)),((-11,-43),(0,-60))]:
            piping([a,b],'d6dc43',2.7,1.8)
    if idx==2:
        band(51,1,'b62b62',9.7,2.9,.4)
        for y in (42,57):
            band(y+1,1,'f572a3',1.65,1.67,1.45)
        for x in (-9,9):
            piping([(x,41),(x,58)],'f8b2be',2.7,1.6)
        piping([(-10,50),(10,50)],'ae2d66',3,2)
        for s in (-1,1):
            for x,y,r in [(32,-45,3),(40,-54,3.8),(34,-61,2.2),(29,-68,4.2),(36,-76,2.7)]:
                stud(s*x,y,'a4d9bb',r,.3)
    if idx==3:
        for s in (-1,1):
            h = -75 if s<0 else 75
            y = 43 if s<0 else 55
            piping([(h,y-27),(h,y),(h,y+28)],'565466',5.6,1.1)
            for k in (-16,-5,6,17):
                stud(h,y+k,'b8aea5',2.55,5.7)
            for x,b,r in [(29,82,4.1),(19,89,3.6),(28,94,2.4),(33,37,2.7),(39,42,2.1)]:
                stud(x*s,b,'3165ac',r,-.27)
        for x,h in [(-21,3),(-14,8),(-7,14),(0,8),(7,17),(14,11),(21,4)]:
            piping([(x,-48-h),(x,-48+h)],'77d5e6',2,1.7)
    if idx==4:
        band(-15,8,'176276',8.6,6.7,1.8,2.28)
        band(-18,8,'45abb3',1.25,1.25,7.9,2.28)
        piping([(21,-20),(17,-33),(8,-44)],'217c8f',6,3)
        piping([(25,-20),(29,-34),(27,-46)],'20677a',5,2)
        stud(23,-19,'31899b',9,6)
    if idx in (5,8):
        mid = -9 if idx==5 else -13
        w = 38 if idx==5 else 24
        band(mid+2,4,'342636',6,5.5,1.8,2.1)
        for x in np.linspace(-w*.81,w*.81,5):
            stud(x,mid-2+4*(x/w)**2,'c4b6ac',2.9,7.2)
        if idx==5:
            pts = [(np.sin(a)*r,-38+np.cos(a)*r) for a,r in zip(np.arange(11)*pi/5,[15,7]*5+[15])]
            for a,b in zip(pts,pts[1:]):
                piping([a,b],'ead4b6',1.4,3.1)
        else:
            for s in (-1,1):
                for tip,h in [(97,-69),(58,-61),(137,-33)]:
                    piping([(s*72,17),(s*(72+tip)*.5,(h+17)*.5),(s*tip,h)],'443757',1.9,.3)
    if idx==6:
        # Brass crescent pin on the back of the knitted brim.
        piping([(-21,76),(-24,67),(-18,60),(-5,60),(6,65),(8,71),(5,75),(-17,76)],'b19879',1.8,1.7)
        piping([(-21,75),(-16,70),(-3,69),(3,71)],'e6cda5',1.4,2.6)
        stud(-20,74,'e1c995',3.3,2.3)
    if idx==7:
        band(79,1,'55412a',8.3,3.2,.1)
        for y in (71,85):
            band(y+1,1,'c49c6e',1.65,1.7,1.7)
        piping([(-37,-89),(-17,-65),(10,-35),(35,-18)],'865b38',7.1,1.5,.54)
        for x,y in [(-20,-73),(-14,-66),(-8,-60),(1,-49),(10,-39),(18,-32),(26,-26)]:
            stud(x,y,'dbb478',1.1,4.35)
        for y in (70,86):
            piping([(-9,y),(9,y)],'dac295',2,4.1)
        for x in (-8,8):
            piping([(x,70),(x,86)],'c29a61',2.1,4.1)
        for a,b in [((12,-60),(37,-60)),((36,-60),(35,-80)),((35,-80),(13,-80)),((13,-80),(12,-60))]:
            piping([a,b],'a47d52',1.25,1.3)
        stud(24,-67,'dcb781',2.4)
    q = np.vstack(verts)
    add(MATTE,q,np.vstack(faces),np.vstack(normals),np.zeros((len(q),2)),np.vstack(colors),np.vstack(skin))


def groom(p,f,n,c,weights):
    if idx in (2,6):
        return
    # Barycentric area sampling keeps the density independent of decimation.
    rng = np.random.default_rng(187+idx)
    tri = p[f]
    av = n[f].mean(1)
    x,y,z = tri.mean(1).T
    area = np.linalg.norm(np.cross(tri[:,1]-tri[:,0],tri[:,2]-tri[:,0]),axis=1)*.5
    area *= fade(av[:,2],.82,.21)*fade(y,-158,-137)
    # Leave the eyelids, lenses and bare nose clear of guard hairs.
    for h,k in [eyeL,eyeR]:
        distance = np.hypot(x-(h-cx)*scale,y-(cy-k)*scale)
        area *= 1-fade(distance,radius*scale*1.65,radius*scale*1.26)*fade(z,7,22)
    if idx == 8:
        area *= fade(abs(x),62,41)
    if idx in (3,7):
        area *= fade(y,133,96)
    if idx==3:
        area *= 1-fade(abs(x),49,64)*fade(y,13,37)
    if idx in (4,5,8):
        area *= 1-fade(y,-39,-27)*fade(y,-1,-10)*fade(abs(x),60,41)
    if idx in (1,7):
        area *= 1-fade(y,5,-12)*fade(y,-107,-81)*fade(abs(x),74,44)
    total = [0,15400,0,8600,14300,14800,0,9300,6100][idx]
    roots = f[rng.choice(len(f),total,p=area/area.sum())]
    bary = rng.dirichlet([1,1,1],total)
    def blend(data):
        return np.einsum('ab,abc->ac',bary,data[roots])
    origin = blend(p)
    normal = unit(blend(n))
    x,y,z = origin.T
    direction = vec(.44*np.tanh(x/38),-.82+1.6*fade(y,60,126),-.17)
    # Temple guard hairs lie towards the nape, crossing the colour seam.
    temple = fade(y,7,33)*fade(y,121,86)*fade(np.abs(x),34,56)*fade(z,-35,15)
    direction[:,2] -= 1.5*temple
    direction = unit(direction+normal*1.24+rng.normal(0,.18,origin.shape))
    length = [0,5.1,0,2.1,4.5,4.6,0,3.1,1.8][idx]*rng.uniform(.6,1.66,total)
    length *= 1+.8*temple
    width = unit(np.cross(direction,rng.standard_normal(origin.shape)))*rng.uniform(.23,.69,total)[:,None]
    start = origin-.63*normal
    tip = origin+direction*length[:,None]
    strands = np.stack([start-width,start+width,tip],axis=1).reshape(-1,3)
    color = blend(c)*rng.uniform(.77,1.18,total)[:,None]
    tint = color[:,None,:]*np.array([.85,1,1.21])[None,:,None]
    add(FUR,strands,np.arange(3*total).reshape(-1,3),normal.repeat(3,0),
        np.zeros((3*total,2)),tint.reshape(-1,3),blend(weights).repeat(3,0))


def add(kind,p,f,n,uv,c,weights):
    if not len(f):
        return
    ids,inverse = np.unique(f,return_inverse=True)
    pieces.append((kind,p[ids],inverse.reshape(-1,3),n[ids],uv[ids],c[ids],weights[ids]))


def export():
    anim = performances()
    buf = bytearray(b'MCM5'+struct.pack('<I',len(anim))+anim)
    for kind,p,f,n,uv,c,weights in pieces:
        assert len(p)<65536 and f.max()<len(p) and np.all(np.isfinite(p))
        palette = np.argsort(-weights,axis=1)[:,:4]
        influence = np.take_along_axis(weights,palette,axis=1)
        packed = np.rint(influence*255/influence.sum(axis=1,keepdims=True))
        packed[:,0] += 255-packed.sum(axis=1)
        assert packed.min()>=0 and packed.max()<=255
        geometry = np.column_stack([p,n,uv]).astype('<f4').view('u1')
        color = np.column_stack([c,np.full(len(p),255)]).clip(0,255)
        data = np.column_stack([geometry,color,packed,palette]).astype('u1')
        buf.extend(struct.pack('<BBHI',SKIN,kind,len(p),f.size))
        buf.extend(data.tobytes())
        buf.extend(f.astype('<u2').tobytes())
    for stage,(p,f,n,uv,c) in enumerate(layers,11):
        header = struct.pack('<BBHI',stage,1,len(p),f.size)
        geometry = np.column_stack([p,n,uv]).astype('<f4').view('u1')
        color = np.column_stack([c,np.full(len(p),255)]).clip(0,255)
        buf.extend(header)
        buf.extend(np.column_stack([geometry,color]).astype('u1').tobytes())
        buf.extend(f.astype('<u2').tobytes())
    out = RES/'companions'/f'marco_companion_{idx}.mesh.b64'
    out.write_bytes(base64.encodebytes(zlib.compress(buf,9)))
    print(NAMES[idx],sum(len(part[2]) for part in pieces),'triangles',out.stat().st_size,'bytes',flush=True)


def make(i,save=False):
    global idx,atlas,cx,cy,eyeL,eyeR,radius,scale,cage,pieces,layers
    idx = i
    atlas,cx,cy,h,eyeL,eyeR,radius = FRAMES[i]
    scale = (254 if i==8 else 289 if i==6 else 306)/h
    cage,pieces = [],[]
    bpy.ops.wm.read_factory_settings(use_empty=True)
    anatomy()
    p,f,n = sculpt()
    if i==8:
        for membrane,faces,normals in wings():
            f = np.vstack([f,faces+len(p)])
            p,n = np.vstack([p,membrane]),np.vstack([n,normals])
    uv,front,sample = projection(p,f,n)
    weights = paint_weights(p)
    p,n = round_sections(p,f)
    layers = eyelids(p,f)
    # Relax across mesh neighbours, never through empty space between the
    # hand and cheek, or across the gap between two legs.
    adjacency = coo_matrix((np.ones(f.size),(f.ravel(),f[:,[1,2,0]].ravel())),shape=(len(p),len(p))).tocsr()
    adjacency = adjacency+adjacency.T
    degree = np.maximum(1,np.asarray(adjacency.sum(axis=1)))
    for _ in range(7):
        weights = .43*weights+.57*(adjacency@weights)/degree
    c = dye(p,n,sample,f,front,adjacency,degree)
    shadow = occlusion(p,f,n,adjacency,degree)
    c *= shadow
    # Wrap the baked front lighting into the shaded sides at grazing angles.
    shade = 1-.12*fade(n[:,2],.54,.04)
    # Subdue stray background highlights at the underside of fur and toes.
    shade -= .24*fade(n[:,2],.36,.09)*fade(p[:,2],29,4)
    add(1,p,f[front],n,uv,255*np.broadcast_to(shade[:,None]*(.58+.42*shadow),p.shape),weights)
    add(MATTE,p,f[~front],n,uv,c,weights)
    fittings(p,f,weights)
    coat = c.copy()
    visible = np.unique(f[front])
    coat[visible] = sample[visible]
    groom(p,f,n,coat,weights)
    export()
    if save:
        save_studio()



def save_studio():
    """Create a self-contained character scene and a short performance loop."""
    scene = bpy.context.scene
    scene.render.engine = 'CYCLES'
    scene.cycles.samples = 6
    scene.cycles.max_bounces = 2
    scene.view_settings.view_transform = 'Standard'
    scene.render.resolution_x = scene.render.resolution_y = 600
    scene.render.resolution_percentage = 100
    scene.render.film_transparent = True
    scene.world = bpy.data.worlds.new('Skylight')
    scene.world.use_nodes = True
    scene.world.node_tree.nodes['Background'].inputs[1].default_value = .63
    for pos,energy,color in [((-270,-385,370),360000,(1,.85,.74)),((80,170,290),360000,(.65,.8,1))]:
        bpy.ops.object.light_add(type='AREA',location=pos)
        lamp = bpy.context.object
        lamp.rotation_euler = (-lamp.location).to_track_quat('-Z','Y').to_euler()
        lamp.data.energy, lamp.data.size, lamp.data.color = energy,330,color
    bpy.ops.object.camera_add(location=(0,-1150,0))
    scene.camera = bpy.context.object
    scene.camera.rotation_euler = (pi/2,0,0)
    scene.camera.data.lens = 64
    scene.camera.data.sensor_width = 20.1
    scene.camera.data.clip_end = 2000
    bpy.ops.object.armature_add(enter_editmode=True)
    arm = bpy.context.object
    arm.name = NAMES[idx]
    bones = arm.data.edit_bones
    bones.remove(bones[0])
    rest = pivots()
    for i,parent in enumerate(PARENTS):
        bone = bones.new(BONES[i])
        bone.head = blender(rest[i])
        bone.tail = blender(rest[i])+[0,0,20]
        if parent>=0:
            bone.parent = bones[BONES[parent]]
    bpy.ops.object.mode_set(mode='OBJECT')
    arm.display_type = 'WIRE'
    p,f,n,uv,c = layers[0]
    lid_weights = np.zeros((len(p),len(BONES)))
    lid_weights[:,2] = 1
    for kind,p,f,n,uv,c,weights in pieces+[(4,p,f,n,uv,c,lid_weights)]:
        name = {0:'Undercoat',1:'Costume',3:'Groom',4:'Blink'}[kind]
        obj = mesh_object(name,p,f)
        mesh = obj.data
        mesh.polygons.foreach_set('use_smooth',np.ones(len(f),dtype=bool))
        mesh.normals_split_custom_set_from_vertices(blender(n).tolist())
        mat = bpy.data.materials.new(name)
        mat.use_nodes = True
        nodes,link = mat.node_tree.nodes,mat.node_tree.links.new
        if kind in (1,4):
            tex = nodes.new('ShaderNodeTexImage')
            tex.image = bpy.data.images.load(str(RES/'companions'/f'coat_{atlas}.png'))
            tex.image.pack()
            tex.location = (-640,260)
            mapped = uv[f.ravel()].copy()
            mapped[:,1] = 1-mapped[:,1]
            mesh.uv_layers.new(name='Wardrobe').data.foreach_set('uv',mapped.astype('f').ravel())
            shader = nodes.new('ShaderNodeEmission')
            shader.location = (-200,340)
            surface = tex.outputs['Color']
            if kind==4:
                layer = mesh.color_attributes.new(name='Lash',type='FLOAT_COLOR',domain='POINT')
                layer.data.foreach_set('color',np.column_stack([(c/255)**2.2,np.ones(len(c))]).astype('f').ravel())
                tint = nodes.new('ShaderNodeVertexColor')
                tint.layer_name = 'Lash'
                mult = nodes.new('ShaderNodeMixRGB')
                mult.blend_type = 'MULTIPLY'
                mult.inputs[0].default_value = 1.
                link(surface,mult.inputs[1])
                link(tint.outputs['Color'],mult.inputs[2])
                surface = mult.outputs[0]
                obj.shape_key_add(name='Open')
                half = obj.shape_key_add(name='Lower')
                shut = obj.shape_key_add(name='Shut')
                for shape,data in zip([half,shut],layers[1:]):
                    shape.data.foreach_set('co',blender(data[0]).astype('f').ravel())
            link(surface,shader.inputs['Color'])
            link(shader.outputs[0],nodes['Material Output'].inputs['Surface'])
        else:
            layer = mesh.color_attributes.new(name='Dye',type='FLOAT_COLOR',domain='POINT')
            dye_rgb = np.clip(c/255,0,1)
            linear = np.where(dye_rgb<=.04045,dye_rgb/12.92,((dye_rgb+.055)/1.055)**2.4)
            layer.data.foreach_set('color',np.column_stack([linear,np.ones(len(c))]).astype('f').ravel())
            tex = nodes.new('ShaderNodeVertexColor')
            tex.layer_name = 'Dye'
            tex.location = (-300,270)
            shader = nodes['Principled BSDF']
            link(tex.outputs[0],shader.inputs['Base Color'])
            shader.inputs['Roughness'].default_value = .81
            shader.inputs['Specular IOR Level'].default_value = .1
        obj.data.materials.append(mat)
        for i,key in enumerate(BONES):
            group = obj.vertex_groups.new(name=key)
            strength = np.rint(weights[:,i]*255)
            for q in np.unique(strength):
                if q:
                    group.add(np.flatnonzero(strength==q).tolist(),float(q/255),'REPLACE')
        obj.parent = arm
        obj.modifiers.new('Deform','ARMATURE').object = arm
    from mathutils import Matrix
    convert = np.array([[1,0,0,0],[0,0,-1,0],[0,1,0,0],[0,0,0,1.]])
    scene.render.fps = 48
    frame = 1
    # Bake local transforms to the same hierarchy with the same binding
    # matrices as the app. Keep every action available on the timeline.
    for clip,duration in CLIPS:
        scene.timeline_markers.new(clip,frame=frame)
        count = int(np.ceil(duration*48))
        for q in [*range(0,count,2),count]:
            motion,blink = perform(clip,q/count,rest)
            for j,name in enumerate(BONES):
                pose = arm.pose.bones[name]
                bind = arm.data.bones[name].matrix_local
                world_pose = Matrix(convert@motion[j]@convert.T)
                if PARENTS[j]>=0:
                    parent_pose = Matrix(convert@motion[PARENTS[j]]@convert.T)
                    world_pose = parent_pose.inverted()@world_pose
                pose.matrix_basis = bind.inverted()@world_pose@bind
                for key in ['location','rotation_quaternion','scale']:
                    pose.keyframe_insert(data_path=key,frame=frame+q)
            half.value = 1-abs(2*blink-1)
            shut.value = max(0,2*blink-1)
            for control in [half,shut]:
                control.keyframe_insert(data_path='value',frame=frame+q)
        frame += count+6
    scene.frame_start,scene.frame_end = 1,frame-6
    scene.frame_set(1)
    focus(arm)
    bpy.ops.wm.save_as_mainfile(filepath=str(STUDIO/f'{idx}_{NAMES[idx]}.blend'),compress=True)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('characters',type=int,nargs='*')
    parser.add_argument('--save',action='store_true',help='Also keep Blender scenes with packed textures')
    args = parser.parse_args()
    for character in args.characters or range(1,9):
        make(character,args.save)

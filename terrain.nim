## Procedural island terrain generator.
##
## Everything is driven by a `MapDef` (loaded from JSON) and is fully
## deterministic: the same seed + parameters always produce the same island,
## on any machine, because we use our own PRNG and noise (no stdlib random).

import std/[math, json, jsonutils, os, sequtils]

type
  MapDef* = object
    name*: string
    seed*: uint32
    gridSize*: int           ## vertices per side (max 256: raylib uses 16-bit indices)
    worldSize*: float32      ## world units across the whole map
    seaLevel*: float32       ## world Y of the water surface
    maxDepth*: float32       ## deepest seabed below sea level
    maxHeight*: float32      ## highest peak above sea level
    islandRadius*: float32   ## 0..1, fraction of half-map covered by the island
    coastNoise*: float32     ## how ragged the coastline is (0 = circle)
    noiseScale*: float32     ## base feature frequency (features per map)
    octaves*: int            ## fBm detail layers
    ridgeWeight*: float32    ## 0 = rolling hills, 1 = sharp ridges in the interior
    warpStrength*: float32   ## domain warp amount (organic, swirly shapes)
    lowlandCurve*: float32   ## >1 flattens lowlands / beaches, sharpens peaks
    erosionDroplets*: int    ## hydraulic erosion particles (0 = off)
    smoothPasses*: int       ## rounding passes after erosion (0 = raw, spiky)
    smoothStrength*: float32 ## 0..1 blend toward neighbour average per pass
    cliffSlope*: float32     ## rise/run above which slopes are kept sharp (cliffs)
    rockSlope*: float32 ## 1 - normal.y where slopes turn to cliff rock (drawn AND impassable)

  Terrain* = object
    def*: MapDef
    n*: int                ## = gridSize
    heights*: seq[float32] ## world-space Y, row-major [z*n + x]

proc defaultMapDef*(): MapDef =
  MapDef(name: "chapter1", seed: 1337, gridSize: 256, worldSize: 1024,
         seaLevel: 0, maxDepth: 30, maxHeight: 120, islandRadius: 0.8,
         coastNoise: 0.35, noiseScale: 3.0, octaves: 6, ridgeWeight: 0.6,
         warpStrength: 0.25, lowlandCurve: 1.6, erosionDroplets: 60000,
         smoothPasses: 4, smoothStrength: 0.7, cliffSlope: 1.2, rockSlope: 0.39)

proc loadMapDef*(path: string): MapDef =
  result = defaultMapDef()
  if fileExists(path):
    result.fromJson(parseFile(path), Joptions(allowMissingKeys: true))
  result.gridSize = clamp(result.gridSize, 16, 256)

proc saveMapDef*(def: MapDef, path: string) =
  createDir(parentDir(path))
  let j = def.toJson
  for k in j.keys.toSeq: # float32 -> tidy decimals (0.8, not 0.800000011920929)
    if j[k].kind == JFloat: j[k] = newJFloat(round(j[k].getFloat * 10000) / 10000)
  writeFile(path, pretty(j))

# ---------------------------------------------------------------- PRNG
type Rng = object
  s: uint64

proc initRng(seed: uint64): Rng = Rng(s: seed xor 0x9E3779B97F4A7C15'u64)

proc next(r: var Rng): uint64 = # splitmix64
  r.s += 0x9E3779B97F4A7C15'u64
  var z = r.s
  z = (z xor (z shr 30)) * 0xBF58476D1CE4E5B9'u64
  z = (z xor (z shr 27)) * 0x94D049BB133111EB'u64
  z xor (z shr 31)

proc nextFloat(r: var Rng): float32 = float32(r.next() shr 40) / float32(1 shl 24)

# ---------------------------------------------------------------- Noise
type Noise = object
  perm: array[512, uint8]

proc initNoise(seed: uint64): Noise =
  var rng = initRng(seed)
  var p: array[256, uint8]
  for i in 0..255: p[i] = uint8(i)
  for i in countdown(255, 1):
    let j = int(rng.next() mod uint64(i + 1))
    swap(p[i], p[j])
  for i in 0..511: result.perm[i] = p[i and 255]

proc fade(t: float32): float32 {.inline.} = t*t*t*(t*(t*6 - 15) + 10)

proc lerp(a, b, t: float32): float32 {.inline.} = a + (b - a) * t

proc grad(h: uint8, x, y: float32): float32 {.inline.} =
  case h and 7
  of 0: x + y
  of 1: -x + y
  of 2: x - y
  of 3: -x - y
  of 4: x
  of 5: -x
  of 6: y
  else: -y

proc perlin(n: Noise, x, y: float32): float32 =
  ## Gradient noise, roughly -1..1
  let xf = floor(x); let yf = floor(y)
  let xi = int(xf) and 255; let yi = int(yf) and 255
  let dx = x - xf; let dy = y - yf
  let u = fade(dx); let v = fade(dy)
  let aa = n.perm[n.perm[xi].int + yi]
  let ab = n.perm[n.perm[xi].int + yi + 1]
  let ba = n.perm[n.perm[xi + 1].int + yi]
  let bb = n.perm[n.perm[xi + 1].int + yi + 1]
  let x1 = lerp(grad(aa, dx, dy), grad(ba, dx - 1, dy), u)
  let x2 = lerp(grad(ab, dx, dy - 1), grad(bb, dx - 1, dy - 1), u)
  lerp(x1, x2, v) * 1.4

proc fbm(n: Noise, x, y: float32, octaves: int): float32 =
  var amp = 0.5f; var freq = 1f; var norm = 0f
  for i in 0..<octaves:
    result += amp * perlin(n, x*freq + float32(i)*17.3, y*freq - float32(i)*9.1)
    norm += amp; amp *= 0.5; freq *= 2.03
  result /= norm

proc ridged(n: Noise, x, y: float32, octaves: int): float32 =
  ## 0..1, sharp crests where the noise crosses zero
  var amp = 0.5f; var freq = 1f; var norm = 0f; var weight = 1f
  for i in 0..<octaves:
    var s = 1 - abs(perlin(n, x*freq + float32(i)*31.7, y*freq + float32(i)*5.3))
    s = s * s * weight
    weight = clamp(s * 2, 0, 1)
    result += s * amp
    norm += amp; amp *= 0.5; freq *= 2.1
  result /= norm

# ---------------------------------------------------------------- Erosion
proc erode(h: var seq[float32], n: int, droplets: int, seed: uint64) =
  ## Particle-based hydraulic erosion (heights in normalised units).
  var rng = initRng(seed + 99)
  const
    inertia = 0.05f
    capacityK = 4f
    minCap = 0.01f
    depositK = 0.3f
    erodeK = 0.3f
    evaporate = 0.02f
    gravity = 4f
    maxSteps = 48
  proc gradAt(h: seq[float32], n: int, px, py: float32): (float32, float32, float32) =
    let x = int(px); let y = int(py)
    let u = px - x.float32; let v = py - y.float32
    let i = y*n + x
    let a = h[i]; let b = h[i+1]; let c = h[i+n]; let d = h[i+n+1]
    ((b - a)*(1 - v) + (d - c)*v,
     (c - a)*(1 - u) + (d - b)*u,
     a*(1-u)*(1-v) + b*u*(1-v) + c*(1-u)*v + d*u*v)
  for _ in 0..<droplets:
    var px = 1 + rng.nextFloat() * float32(n - 3)
    var py = 1 + rng.nextFloat() * float32(n - 3)
    var dx = 0f; var dy = 0f; var speed = 1f; var water = 1f; var sediment = 0f
    for _ in 0..<maxSteps:
      let x = int(px); let y = int(py)
      let u = px - x.float32; let v = py - y.float32
      let (gx, gy, hOld) = gradAt(h, n, px, py)
      dx = dx*inertia - gx*(1 - inertia)
      dy = dy*inertia - gy*(1 - inertia)
      let l = sqrt(dx*dx + dy*dy)
      if l < 1e-6: break
      dx /= l; dy /= l
      px += dx; py += dy
      if px < 1 or py < 1 or px >= float32(n - 2) or py >= float32(n - 2): break
      let hNew = gradAt(h, n, px, py)[2]
      let dh = hNew - hOld
      let cap = max(-dh * speed * water * capacityK, minCap)
      let i = y*n + x
      if sediment > cap or dh > 0:
        let amt = if dh > 0: min(dh, sediment) else: (sediment - cap) * depositK
        sediment -= amt
        h[i] += amt*(1-u)*(1-v); h[i+1] += amt*u*(1-v)
        h[i+n] += amt*(1-u)*v; h[i+n+1] += amt*u*v
      else:
        let amt = min((cap - sediment) * erodeK, -dh)
        h[i] -= amt*(1-u)*(1-v); h[i+1] -= amt*u*(1-v)
        h[i+n] -= amt*(1-u)*v; h[i+n+1] -= amt*u*v
        sediment += amt
      speed = sqrt(max(speed*speed + dh*gravity, 0))
      water *= 1 - evaporate

# ---------------------------------------------------------------- Generation
proc generate*(def: MapDef): Terrain =
  let n = def.gridSize
  result.def = def
  result.n = n
  result.heights = newSeq[float32](n*n)
  let noise = initNoise(def.seed.uint64)
  let warpN = initNoise(def.seed.uint64 + 1)
  let coastN = initNoise(def.seed.uint64 + 2)

  var e = newSeq[float32](n*n)
  var maxE = 1e-6f
  for z in 0..<n:
    for x in 0..<n:
      # normalised coords -1..1 across the map
      let nx = float32(x) / float32(n - 1) * 2 - 1
      let nz = float32(z) / float32(n - 1) * 2 - 1
      # island mask: warped radial distance, 0 at centre, 1 at the coast
      let coast = fbm(coastN, nx*1.8, nz*1.8, 5)
      let d = sqrt(nx*nx + nz*nz) / max(def.islandRadius, 0.05) * (1 +
          coast*def.coastNoise)
      let base = 1 - d # >0 on land, <0 at sea
                       # domain-warped terrain noise
      var sx = nx * def.noiseScale; var sz = nz * def.noiseScale
      sx += fbm(warpN, sx, sz, 3) * def.warpStrength * def.noiseScale
      sz += fbm(warpN, sx + 5.2, sz + 1.3, 3) * def.warpStrength * def.noiseScale
      let hills = fbm(noise, sx, sz, def.octaves) * 0.5 + 0.5
      let ridges = ridged(noise, sx * 0.7, sz * 0.7, def.octaves)
      let interior = clamp(base * 2.5, 0, 1)
      let land = lerp(hills, ridges, def.ridgeWeight * interior)
      let v = base * 0.4 + (land - 0.4) * 1.3 * clamp(base + 0.5, 0, 1)
      e[z*n + x] = v
      maxE = max(maxE, v)

  # Map: land -> 0..1 (with lowland curve), sea -> -1..0
  for v in e.mitems:
    if v > 0: v = pow(v / maxE, def.lowlandCurve)
    else: v = max(v / 0.35, -1)

  if def.erosionDroplets > 0:
    erode(e, n, def.erosionDroplets, def.seed.uint64)

  for i, v in e:
    result.heights[i] =
      if v >= 0: def.seaLevel + min(v, 1) * def.maxHeight
      else: def.seaLevel + max(v, -1) * def.maxDepth

  # Cliff-preserving smoothing: round off bumps and spikes, but leave
  # steep faces (slope above cliffSlope) untouched so cliffs stay crisp.
  let cell = def.worldSize / float32(n - 1)
  var h = result.heights
  var tmp = h
  for _ in 0..<def.smoothPasses:
    for z in 1..<n-1:
      for x in 1..<n-1:
        let i = z*n + x
        var sum = 0f
        for dz in -1..1:
          for dx in -1..1:
            sum += h[i + dz*n + dx]
        let avg = sum / 9
        # Central-difference slope: on a cliff one side is high and the other
        # low, so it's steep. On a spike both sides are low and cancel out,
        # so spikes read as "flat" and get smoothed away.
        let gx = (h[i+1] - h[i-1]) / (2*cell)
        let gz = (h[i+n] - h[i-n]) / (2*cell)
        let slope = sqrt(gx*gx + gz*gz)
        let t = clamp((slope - def.cliffSlope * 0.6) / (def.cliffSlope * 0.4),
            0, 1)
        # Strong local peaks/pits (spikes) are always flattened, even on slopes.
        let spike = clamp(abs(avg - h[i]) / (cell * 0.25), 0, 1)
        let w = def.smoothStrength * max(1 - t, spike)
        tmp[i] = h[i] + (avg - h[i]) * w
    swap(h, tmp)
  result.heights = h

# ---------------------------------------------------------------- Queries
proc cellSize*(t: Terrain): float32 = t.def.worldSize / float32(t.n - 1)

proc heightAt*(t: Terrain, worldX, worldZ: float32): float32 =
  ## Bilinear height at world (x, z); map is centred on the origin.
  let half = t.def.worldSize * 0.5
  let gx = clamp((worldX + half) / t.cellSize, 0, float32(t.n - 1))
  let gz = clamp((worldZ + half) / t.cellSize, 0, float32(t.n - 1))
  let x0 = min(int(gx), t.n - 2); let z0 = min(int(gz), t.n - 2)
  let tx = gx - x0.float32; let tz = gz - z0.float32
  let h = t.heights
  let i = z0*t.n + x0
  let top = h[i]*(1 - tx) + h[i+1]*tx
  let bot = h[i+t.n]*(1 - tx) + h[i+t.n+1]*tx
  top*(1 - tz) + bot*tz

proc slopeAt*(t: Terrain, x, z: float32): float32

proc findSpawn*(t: Terrain): (float32, float32) =
  ## Nearest gentle land point to the map centre.
  var best = float32.high
  let half = t.def.worldSize * 0.5
  for z in countup(2, t.n - 3, 2):
    for x in countup(2, t.n - 3, 2):
      let h = t.heights[z*t.n + x] - t.def.seaLevel
      if h > 3 and h < t.def.maxHeight * 0.25:
        let wx = float32(x) * t.cellSize - half
        let wz = float32(z) * t.cellSize - half
        let d = wx*wx + wz*wz
        if d < best and t.slopeAt(wx, wz) < t.def.rockSlope * 0.5:
          best = d; result = (wx, wz)

# ---------------------------------------------------------------- Surface rules
# Single source of truth for "what is the ground here?". The shader uses the
# same thresholds (seaLevel, rockSlope), so what you SEE as cliff is what the
# game TREATS as cliff. Future gameplay (units, AI pathing, speed modifiers)
# should query these procs rather than re-deriving heights/slopes.

type
  Surface* = enum
    sDeepWater, sShallows, sSand, sGrass, sRock, sCliff, sSnow

  Mobility* = object
    ## What a unit can cross. One per vehicle/unit type.
    maxSurface*: set[Surface] ## surfaces it may enter
    maxWadeDepth*: float32    ## how far below sea level it may go

const TruckMobility* = Mobility(
  maxSurface: {sShallows, sSand, sGrass, sRock, sSnow},
  maxWadeDepth: 0.5)

proc slopeAt*(t: Terrain, x, z: float32): float32 =
  ## 1 - normal.y, same measure the shader uses (0 = flat, ~1 = vertical).
  let c = t.cellSize
  let gx = (t.heightAt(x + c, z) - t.heightAt(x - c, z)) / (2*c)
  let gz = (t.heightAt(x, z + c) - t.heightAt(x, z - c)) / (2*c)
  1 - 1 / sqrt(1 + gx*gx + gz*gz)

proc surfaceAt*(t: Terrain, x, z: float32): Surface =
  let d = t.def
  let rel = (t.heightAt(x, z) - d.seaLevel) / d.maxHeight
  if rel < -0.1: return sDeepWater
  if rel < 0: return sShallows
  if t.slopeAt(x, z) > d.rockSlope: return sCliff
  if rel < 0.03: sSand
  elif rel > 0.81: sSnow
  elif rel > 0.57: sRock
  else: sGrass

proc canEnter*(t: Terrain, x, z: float32, m: Mobility): bool =
  if t.heightAt(x, z) < t.def.seaLevel - m.maxWadeDepth: return false
  t.surfaceAt(x, z) in m.maxSurface

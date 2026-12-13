import raylib
import std/os
import std/math
import terrain

const MapFile = "maps/chapter1.json"

# GLSL 330 Vertex Shader
const VertexShader = """
#version 330

in vec3 vertexPosition;
in vec2 vertexTexCoord;
in vec3 vertexNormal;
in vec4 vertexColor;

uniform mat4 mvp;
uniform mat4 matModel;
uniform mat4 matNormal;

out vec3 fragPosition;
out vec2 fragTexCoord;
out vec4 fragColor;
out vec3 fragNormal;

void main()
{
    fragPosition = vec3(matModel * vec4(vertexPosition, 1.0));
    fragTexCoord = vertexTexCoord;
    fragColor = vertexColor;
    fragNormal = normalize(vec3(matNormal * vec4(vertexNormal, 0.0)));

    gl_Position = mvp * vec4(vertexPosition, 1.0);
}
"""

# GLSL 330 Fragment Shader: fully procedural terrain texturing
# (sand near sea level -> fuzzy grass -> rock on heights/steep slopes -> snow on peaks)
const FragmentShader = """
#version 330

in vec3 fragPosition;
in vec2 fragTexCoord;
in vec4 fragColor;
in vec3 fragNormal;

out vec4 finalColor;

uniform vec4 colDiffuse;
uniform vec3 lightDir;
uniform vec4 lightColor;
uniform vec4 ambientLight;
uniform vec3 viewPos;
uniform float seaLevel;
uniform float maxHeight;
uniform float rockSlope;   // shared with gameplay: steeper = impassable cliff
uniform vec3 fogColor;
uniform float fogDensity;

float hash(vec2 p) {
    p = fract(p * vec2(123.34, 456.21));
    p += dot(p, p + 45.32);
    return fract(p.x * p.y);
}

float vnoise(vec2 p) {
    vec2 i = floor(p);
    vec2 f = fract(p);
    vec2 u = f * f * (3.0 - 2.0 * f);
    return mix(mix(hash(i), hash(i + vec2(1, 0)), u.x),
               mix(hash(i + vec2(0, 1)), hash(i + vec2(1, 1)), u.x), u.y);
}

float fbm(vec2 p) {
    float v = 0.0, a = 0.5;
    for (int i = 0; i < 4; i++) { v += a * vnoise(p); p = p * 2.03 + 17.1; a *= 0.5; }
    return v;
}

void main()
{
    vec3 normal = normalize(fragNormal);
    vec2 p = fragPosition.xz;
    float dist = length(viewPos - fragPosition);
    float detail = clamp(1.0 - dist / 350.0, 0.0, 1.0);   // fade fine noise to avoid shimmer

    float macroN = fbm(p * 0.008);
    float midN   = fbm(p * 0.07);
    float fineN  = vnoise(p * 1.7);
    float microN = vnoise(p * 7.0);

    float h = (fragPosition.y - seaLevel) / maxHeight;   // 0 = shore, 1 = max peak
    float slope = 1.0 - normal.y;                         // 0 = flat
    float j = (midN - 0.5) * 0.08;                        // wobble for organic borders
    float hh = h + j;

    // --- material colours
    vec3 sand = mix(vec3(0.74, 0.68, 0.49), vec3(0.86, 0.80, 0.62), midN);
    sand *= mix(1.0, 0.88 + 0.24 * fineN, detail);

    vec3 grass = mix(vec3(0.17, 0.34, 0.10), vec3(0.36, 0.50, 0.16), macroN);
    grass = mix(grass, vec3(0.45, 0.48, 0.22), smoothstep(0.25, 0.5, hh) * 0.6); // drier uplands
    float fuzz = microN * 0.6 + fineN * 0.4;
    grass *= mix(1.0, 0.65 + 0.7 * fuzz, detail);
    grass *= 0.85 + 0.3 * midN;

    float strata = sin(fragPosition.y * 0.9 + midN * 5.0) * 0.5 + 0.5;
    vec3 rock = mix(vec3(0.33, 0.31, 0.29), vec3(0.52, 0.50, 0.47), strata * 0.6 + macroN * 0.4);
    rock *= mix(1.0, 0.8 + 0.4 * fineN, detail);

    vec3 snow = vec3(0.93, 0.95, 1.0) * mix(1.0, 0.94 + 0.06 * fineN, detail);

    vec3 seabed = vec3(0.30, 0.34, 0.27) * (0.8 + 0.4 * midN);

    // --- blend weights
    float sandW  = 1.0 - smoothstep(0.015, 0.045, hh);
    float rockW  = max(smoothstep(rockSlope - 0.09, rockSlope + 0.09, slope + j), smoothstep(0.5, 0.65, hh));
    float snowW  = smoothstep(0.76, 0.86, hh) * (1.0 - smoothstep(0.35, 0.6, slope));

    vec3 col = mix(grass, sand, sandW);
    col = mix(col, rock, rockW);
    col = mix(col, snow, snowW);
    if (hh < 0.0) col = mix(sand * 0.75, seabed, smoothstep(0.0, -0.12, hh));

    // --- lighting
    vec3 L = normalize(lightDir);
    float diff = max(dot(normal, L), 0.0);
    vec3 viewDir = normalize(viewPos - fragPosition);
    float spec = pow(max(dot(normal, normalize(L + viewDir)), 0.0), 24.0) * (0.05 + 0.3 * snowW);
    vec3 lit = col * (ambientLight.rgb + diff * lightColor.rgb) + spec * lightColor.rgb;

    // --- distance fog
    float fog = 1.0 - exp(-dist * fogDensity);
    finalColor = vec4(mix(lit, fogColor, fog) * colDiffuse.rgb, 1.0);
}
"""

# Vector3 Math Helpers for 3D Surface Normal & Basis Calculations
proc `+`(a, b: Vector3): Vector3 = Vector3(x: a.x + b.x, y: a.y + b.y, z: a.z + b.z)
proc `-`(a, b: Vector3): Vector3 = Vector3(x: a.x - b.x, y: a.y - b.y, z: a.z - b.z)
proc `*`(v: Vector3, s: float32): Vector3 = Vector3(x: v.x * s, y: v.y * s,
    z: v.z * s)
proc `/`(v: Vector3, s: float32): Vector3 = Vector3(x: v.x / s, y: v.y / s,
    z: v.z / s)

proc dot(a, b: Vector3): float32 = a.x * b.x + a.y * b.y + a.z * b.z

proc cross(a, b: Vector3): Vector3 =
  Vector3(
    x: a.y * b.z - a.z * b.y,
    y: a.z * b.x - a.x * b.z,
    z: a.x * b.y - a.y * b.x
  )

proc length(v: Vector3): float32 = sqrt(v.x * v.x + v.y * v.y + v.z * v.z)

proc normalize(v: Vector3): Vector3 =
  let len = v.length
  if len > 0.00001f: v / len else: Vector3(x: 0, y: 1, z: 0)

proc mix(a, b: Vector3, t: float32): Vector3 =
  a * (1.0f - t) + b * t

# Build GPU vertex positions + normals for the generated terrain.
# Vertex order matches raylib's genMeshPlane: index = x + z*n, centred on origin.
proc terrainBuffers(t: Terrain): (seq[Vector3], seq[Vector3]) =
  let n = t.n
  let cell = t.cellSize
  let half = t.def.worldSize * 0.5
  var pos = newSeq[Vector3](n * n)
  var nrm = newSeq[Vector3](n * n)
  template H(x, z: int): float32 = t.heights[clamp(z, 0, n-1) * n + clamp(x, 0, n-1)]
  for z in 0..<n:
    for x in 0..<n:
      pos[x + z*n] = Vector3(x: x.float32 * cell - half, y: H(x, z),
          z: z.float32 * cell - half)
      nrm[x + z*n] = normalize(Vector3(x: H(x-1, z) - H(x+1, z), y: 2 * cell,
          z: H(x, z-1) - H(x, z+1)))
  (pos, nrm)

proc asBytes[T](s: seq[T]): seq[byte] =
  ## naylib's updateMeshBuffer passes data.len as a BYTE count, so hand it bytes.
  result = newSeq[byte](s.len * sizeof(T))
  if s.len > 0: copyMem(result[0].addr, s[0].unsafeAddr, result.len)

proc uploadTerrain(mesh: var Mesh, t: Terrain) =
  let (pos, nrm) = terrainBuffers(t)
  updateMeshBuffer(mesh, 0, asBytes(pos), 0) # buffer 0 = positions
  updateMeshBuffer(mesh, 2, asBytes(nrm), 0) # buffer 2 = normals

proc main() =
  initWindow(1200, 800, "Nim Mini World - Vehicle Drive & Terrain Elevation")
  setTargetFPS(60)

  # Load (or create) the map definition and generate the island
  var mapDef = loadMapDef(MapFile)
  if not fileExists(MapFile): saveMapDef(mapDef, MapFile)
  var terra = generate(mapDef)

  # Grid mesh with the right vertex layout; heights/normals are pushed to the GPU
  var mapMesh = genMeshPlane(mapDef.worldSize, mapDef.worldSize, int32(terra.n -
      1), int32(terra.n - 1))
  uploadTerrain(mapMesh, terra)
  var mapModel = loadModelFromMesh(mapMesh)
  let mapPos = Vector3(x: 0, y: 0, z: 0) # mesh is already centred on the origin

  # Load Vehicle Model
  var vehicleModel = loadModel("assets/vehicle-truck.glb")

  # Vehicle State
  let (spawnX, spawnZ) = findSpawn(terra)
  var vehiclePos = Vector3(x: spawnX, y: 0.0, z: spawnZ)
  var vehicleYaw: float32 = 0.0 # Yaw angle in degrees
  var vehicleSpeed: float32 = 0.0
  var currentNormal = Vector3(x: 0.0, y: 1.0, z: 0.0) # Vehicle surface orientation normal

  const MaxForwardSpeed = 30.0
  const MaxReverseSpeed = -15.0
  const Acceleration = 40.0
  const Friction = 25.0
  const TurnSpeed = 130.0 # degrees per second

  # Initial position on terrain height
  vehiclePos.y = terra.heightAt(vehiclePos.x, vehiclePos.z)

  # Load Shader
  let shader = loadShaderFromMemory(VertexShader, FragmentShader)

  # Get uniform locations
  let locLightDir = getShaderLocation(shader, "lightDir")
  let locLightColor = getShaderLocation(shader, "lightColor")
  let locAmbient = getShaderLocation(shader, "ambientLight")
  let locViewPos = getShaderLocation(shader, "viewPos")
  let locSeaLevel = getShaderLocation(shader, "seaLevel")
  let locMaxHeight = getShaderLocation(shader, "maxHeight")
  let locRockSlope = getShaderLocation(shader, "rockSlope")
  let locFogColor = getShaderLocation(shader, "fogColor")
  let locFogDensity = getShaderLocation(shader, "fogDensity")
  let skyColor = Color(r: 158, g: 199, b: 235, a: 255)
  setShaderValue(shader, locFogColor, Vector3(x: 158/255, y: 199/255, z: 235/255))
  setShaderValue(shader, locFogDensity, 0.0012f)
  proc applyMapUniforms(def: MapDef) =
    setShaderValue(shader, locSeaLevel, def.seaLevel)
    setShaderValue(shader, locMaxHeight, def.maxHeight)
    setShaderValue(shader, locRockSlope, def.rockSlope)
  applyMapUniforms(mapDef)

  # Set Sun light properties
  var sunDirection = Vector3(x: 0.5, y: 1.0, z: 0.3)
  var sunColor = Vector4(x: 1.0, y: 0.95, z: 0.8, w: 1.0)
  var ambientColor = Vector4(x: 0.25, y: 0.25, z: 0.35, w: 1.0)

  setShaderValue(shader, locLightDir, sunDirection)
  setShaderValue(shader, locLightColor, sunColor)
  setShaderValue(shader, locAmbient, ambientColor)

  # Attach shader & textures to map model material
  Model(mapModel).materials[0].shader = shader

  # Position sun indicator in sky
  let sunPos = Vector3(x: 120.0, y: 240.0, z: 70.0)

  var camera = Camera3D(
    position: Vector3(x: 0, y: 20, z: 30),
    target: Vector3(x: 0, y: 0, z: 0),
    up: Vector3(x: 0, y: 1, z: 0),
    fovy: 45.0,
    projection: Perspective
  )

  type CamMode = enum cmVehicle, cmFree, cmMap
  var camMode = cmVehicle
  var prevCamMode = cmVehicle
  var mapYaw: float32 = 0.0
  var mapPitch: float32 = 60.0
  var mapDist: float32 = mapDef.worldSize * 1.15

  disableCursor()

  while not windowShouldClose():
    let dt = getFrameTime()

    # Toggle Free / Vehicle camera with 'C' key
    if isKeyPressed(C):
      camMode = if camMode == cmVehicle: cmFree else: cmVehicle
      if camMode == cmVehicle: disableCursor() else: enableCursor()

    # Toggle Map Overview camera with 'M' key
    if isKeyPressed(M):
      if camMode == cmMap:
        camMode = prevCamMode
        if camMode == cmVehicle: disableCursor() else: enableCursor()
      else:
        prevCamMode = camMode
        camMode = cmMap
        enableCursor()

    # Keyboard Controls for Vehicle (disabled while in Map View)
    var accelerating = false

    if camMode != cmMap:
      if isKeyDown(W) or isKeyDown(Up):
        accelerating = true
        vehicleSpeed += Acceleration * dt
        if vehicleSpeed > MaxForwardSpeed:
          vehicleSpeed = MaxForwardSpeed

      if isKeyDown(S) or isKeyDown(Down):
        accelerating = true
        vehicleSpeed -= Acceleration * dt
        if vehicleSpeed < MaxReverseSpeed:
          vehicleSpeed = MaxReverseSpeed

    if not accelerating:
      if vehicleSpeed > 0.0:
        vehicleSpeed -= Friction * dt
        if vehicleSpeed < 0.0: vehicleSpeed = 0.0
      elif vehicleSpeed < 0.0:
        vehicleSpeed += Friction * dt
        if vehicleSpeed > 0.0: vehicleSpeed = 0.0

    if camMode != cmMap:
      if isKeyDown(A) or isKeyDown(Left):
        let dir = if vehicleSpeed >= 0.0: 1.0 else: -1.0
        vehicleYaw += TurnSpeed * dt * dir

      if isKeyDown(D) or isKeyDown(Right):
        let dir = if vehicleSpeed >= 0.0: 1.0 else: -1.0
        vehicleYaw -= TurnSpeed * dt * dir

    # Update vehicle movement position
    let yawRad = vehicleYaw * (PI / 180.0)
    let flatFwd = Vector3(x: sin(yawRad), y: 0.0, z: cos(yawRad))
    let flatRight = Vector3(x: cos(yawRad), y: 0.0, z: -sin(yawRad))

    vehiclePos.x += flatFwd.x * vehicleSpeed * dt
    vehiclePos.z += flatFwd.z * vehicleSpeed * dt

    # Clamp vehicle position within terrain bounds
    let edge = mapDef.worldSize * 0.5 - 10.0
    vehiclePos.x = clamp(vehiclePos.x, -edge, edge)
    vehiclePos.z = clamp(vehiclePos.z, -edge, edge)

    # Terrain rules: no driving into deep water or up/down cliffs.
    # Check the centre and the leading bumper (front when driving, rear when reversing).
    # If we're already somewhere illegal (e.g. after F5 regenerate), allow escaping.
    proc legalAt(p: Vector3): bool =
      let lead = p + flatFwd * (if vehicleSpeed >= 0: 4.0f else: -4.0f)
      terra.canEnter(p.x, p.z, TruckMobility) and terra.canEnter(lead.x, lead.z, TruckMobility)
    let prevPos = vehiclePos - flatFwd * (vehicleSpeed * dt)
    if not legalAt(vehiclePos) and legalAt(prevPos):
      vehiclePos.x -= flatFwd.x * vehicleSpeed * dt
      vehiclePos.z -= flatFwd.z * vehicleSpeed * dt
      vehicleSpeed = 0.0

    # Map definition hot-keys: F5 reload file, [ ] change seed, F6 save
    var regen = false
    if isKeyPressed(F5):
      let gs = terra.n
      mapDef = loadMapDef(MapFile)
      mapDef.gridSize = gs # grid resolution needs a restart to change
      regen = true
    if isKeyPressed(LeftBracket):
      mapDef.seed -= 1; regen = true
    if isKeyPressed(RightBracket):
      mapDef.seed += 1; regen = true
    if isKeyPressed(F6):
      saveMapDef(mapDef, MapFile)
    if regen:
      terra = generate(mapDef)
      uploadTerrain(Model(mapModel).meshes[0], terra)
      applyMapUniforms(mapDef)
      let (sx, sz) = findSpawn(terra)
      vehiclePos.x = sx; vehiclePos.z = sz; vehicleSpeed = 0

    # Base probe dimensions around vehicle chassis
    let halfL = 4.0f
    let halfW = 2.5f

    # Sample 4 base corner probe locations around vehicle footprint
    let posFL = vehiclePos + flatFwd * halfL - flatRight * halfW
    let posFR = vehiclePos + flatFwd * halfL + flatRight * halfW
    let posBL = vehiclePos - flatFwd * halfL - flatRight * halfW
    let posBR = vehiclePos - flatFwd * halfL + flatRight * halfW

    let hFL = terra.heightAt(posFL.x, posFL.z)
    let hFR = terra.heightAt(posFR.x, posFR.z)
    let hBL = terra.heightAt(posBL.x, posBL.z)
    let hBR = terra.heightAt(posBR.x, posBR.z)

    # Average height beneath vehicle base
    vehiclePos.y = (hFL + hFR + hBL + hBR) * 0.25f

    # 3D base corner vectors
    let pFL = Vector3(x: posFL.x, y: hFL, z: posFL.z)
    let pFR = Vector3(x: posFR.x, y: hFR, z: posFR.z)
    let pBL = Vector3(x: posBL.x, y: hBL, z: posBL.z)
    let pBR = Vector3(x: posBR.x, y: hBR, z: posBR.z)

    # Calculate ground surface normal from base corner vectors
    let n1 = cross(pFL - pBL, pFR - pBL)
    let n2 = cross(pBR - pFR, pBL - pFR)
    var targetNormal = normalize(n1 + n2)
    if targetNormal.y < 0.1f: targetNormal = Vector3(x: 0.0, y: 1.0, z: 0.0)

    # Smooth normal transition for vehicle suspension damping
    currentNormal = normalize(mix(currentNormal, targetNormal, min(dt * 12.0f, 1.0f)))

    # Construct vehicle orientation basis
    let upVec = currentNormal
    let fwdProj = flatFwd - upVec * dot(flatFwd, upVec)
    let vFwd = normalize(fwdProj)
    let vRight = normalize(cross(upVec, vFwd))

    # Apply 3D rotation transform matrix to vehicle model (model faces -Z)
    let mRight = vRight * -1.0f
    let mFwd = vFwd * -1.0f

    Model(vehicleModel).transform = Matrix(
      m0: mRight.x, m4: upVec.x, m8: mFwd.x, m12: 0.0,
      m1: mRight.y, m5: upVec.y, m9: mFwd.y, m13: 0.0,
      m2: mRight.z, m6: upVec.z, m10: mFwd.z, m14: 0.0,
      m3: 0.0, m7: 0.0, m11: 0.0, m15: 1.0
    )

    # Camera Logic
    case camMode
    of cmVehicle:
      const camDistance = 22.0
      const camHeight = 9.0

      # Position camera behind and a little above the vehicle, looking towards it
      camera.position = Vector3(
        x: vehiclePos.x - flatFwd.x * camDistance,
        y: vehiclePos.y + camHeight,
        z: vehiclePos.z - flatFwd.z * camDistance
      )
      camera.target = Vector3(
        x: vehiclePos.x,
        y: vehiclePos.y + 2.5,
        z: vehiclePos.z
      )
      camera.up = Vector3(x: 0, y: 1, z: 0)
    of cmFree:
      updateCamera(camera, Free)
    of cmMap:
      if isKeyDown(A) or isKeyDown(Left): mapYaw -= 60.0f * dt
      if isKeyDown(D) or isKeyDown(Right): mapYaw += 60.0f * dt
      if isKeyDown(W) or isKeyDown(Up): mapPitch = clamp(mapPitch + 45.0f * dt,
          25.0f, 88.0f)
      if isKeyDown(S) or isKeyDown(Down): mapPitch = clamp(mapPitch - 45.0f *
          dt, 25.0f, 88.0f)
      let wheel = getMouseWheelMove()
      if wheel != 0.0f:
        mapDist = clamp(mapDist - wheel * mapDef.worldSize * 0.08f,
                        mapDef.worldSize * 0.25f, mapDef.worldSize * 2.2f)
      let yr = mapYaw * (PI / 180.0f)
      let pr = mapPitch * (PI / 180.0f)
      let horiz = cos(pr) * mapDist
      camera.position = Vector3(
        x: sin(yr) * horiz,
        y: mapDef.seaLevel + sin(pr) * mapDist,
        z: cos(yr) * horiz
      )
      camera.target = Vector3(x: 0.0f, y: mapDef.seaLevel, z: 0.0f)
      camera.up = Vector3(x: 0.0f, y: 1.0f, z: 0.0f)

    # Disable distance fog in Map View so the whole island stays crisp
    setShaderValue(shader, locFogDensity, if camMode ==
        cmMap: 0.0f else: 0.0012f)

    # Pass camera view position to shader for specular highlights
    setShaderValue(shader, locViewPos, camera.position)

    beginDrawing()
    clearBackground(skyColor)

    beginMode3D(camera)
    # Draw 3D floor terrain model with blended tile shader
    drawModel(Model(mapModel), mapPos, 1.0f, White)

    # Draw Vehicle model positioned on terrain with base orientation matrix applied
    drawModel(Model(vehicleModel), vehiclePos, 5.0f, White)
    if camMode == cmMap:
      # Beacon above the truck so it's easy to spot from map altitude
      drawSphere(Vector3(x: vehiclePos.x, y: vehiclePos.y + 18.0f,
          z: vehiclePos.z), 10.0f, Red)

    # Translucent sea surface, extending well past the island
    drawPlane(Vector3(x: 0, y: mapDef.seaLevel, z: 0),
              Vector2(x: mapDef.worldSize * 4, y: mapDef.worldSize * 4),
              Color(r: 30, g: 95, b: 145, a: 170))

    # Draw visual sun sphere in sky
    drawSphere(sunPos, 8.0, Yellow)

    endMode3D()

    drawFPS(10, 10)

    case camMode
    of cmVehicle:
      drawText("Vehicle Controls: W/S (Forward/Reverse) | A/D (Steer Left/Right)",
          10, 35, 20, Darkgray)
      drawText("Camera pinned behind vehicle. 'C' Free Cam | 'M' Map View",
          10, 60, 18, Maroon)
    of cmFree:
      drawText("Free Camera Active: WASD + Mouse | 'C' Vehicle Cam | 'M' Map View",
          10, 35, 20, Darkgray)
    of cmMap:
      drawText("Map View: A/D Orbit | W/S Tilt | Mouse Wheel Zoom | 'M' Return",
          10, 35, 20, Darkgray)

    drawText("Vehicle Pos: (" & $vehiclePos.x.int & ", " & $vehiclePos.y.int &
        ", " & $vehiclePos.z.int & ") | Yaw: " & $vehicleYaw.int & " deg", 10,
        85, 18, Darkgray)

    drawText("Map '" & mapDef.name & "' seed " & $mapDef.seed &
        " | F5 reload json | [ ] seed | F6 save", 10, 110, 18, Darkblue)

    if isKeyPressed(P):
      takeScreenshot("vehicle_preview.png")

    endDrawing()

main()
closeWindow()


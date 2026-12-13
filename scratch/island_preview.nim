import ../terrain, std/[times, monotimes]
let def = loadMapDef("maps/chapter1.json")
let t0 = getMonoTime()
let t = generate(def)
echo "generated in ", (getMonoTime() - t0).inMilliseconds, " ms"
var f = open("scratch/island_preview.ppm", fmWrite)
f.write("P6 " & $t.n & " " & $t.n & " 255\n")
var land = 0
for h in t.heights:
  let v = (h - def.seaLevel)
  var c: array[3, uint8]
  if v < 0: c = [20'u8, uint8(60 + 80*(1+v/def.maxDepth)), uint8(120 + 100*(1+v/def.maxDepth))]
  else:
    inc land
    let k = v / def.maxHeight
    if k < 0.03: c = [220'u8, 200, 150]
    elif k < 0.5: c = [uint8(50+150*k), uint8(130+100*k), 50]
    elif k < 0.8: c = [uint8(130*k+30), uint8(120*k+30), uint8(110*k+30)]
    else: c = [240'u8, 240, 250]
  discard f.writeBuffer(c[0].addr, 3)
f.close
echo "land fraction ", land / t.heights.len, " max ", max(t.heights), " min ", min(t.heights)

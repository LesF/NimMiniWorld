import ../terrain
proc spikes(t: Terrain): int =
  let n = t.n
  for z in 1..<n-1:
    for x in 1..<n-1:
      let i = z*n+x
      var avg = 0f
      for d in [-1, 1, -n, n, -n-1, -n+1, n-1, n+1]: avg += t.heights[i+d]
      avg /= 8
      if abs(t.heights[i] - avg) > 1.5: inc result
var d = loadMapDef("maps/chapter1.json")
echo "spikes with smoothing: ", spikes(generate(d))
d.smoothPasses = 0
echo "spikes without:        ", spikes(generate(d))
proc steep(t: Terrain): int =
  let n = t.n; let c = t.cellSize
  for z in 1..<n-1:
    for x in 1..<n-1:
      let i = z*n+x
      let gx = (t.heights[i+1]-t.heights[i-1])/(2*c); let gz = (t.heights[i+n]-t.heights[i-n])/(2*c)
      if gx*gx+gz*gz > 1.0: inc result
var d2 = loadMapDef("maps/chapter1.json")
echo "cliff cells with smoothing: ", steep(generate(d2))
d2.smoothPasses = 0
echo "cliff cells without:        ", steep(generate(d2))

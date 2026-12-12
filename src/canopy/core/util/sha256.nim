## SHA-256 (FIPS 180-4) for the OSC 7577 report digest.
import std/[bitops, strutils]

const k = [
  0x428a2f98'u32, 0x71374491'u32, 0xb5c0fbcf'u32, 0xe9b5dba5'u32,
  0x3956c25b'u32, 0x59f111f1'u32, 0x923f82a4'u32, 0xab1c5ed5'u32,
  0xd807aa98'u32, 0x12835b01'u32, 0x243185be'u32, 0x550c7dc3'u32,
  0x72be5d74'u32, 0x80deb1fe'u32, 0x9bdc06a7'u32, 0xc19bf174'u32,
  0xe49b69c1'u32, 0xefbe4786'u32, 0x0fc19dc6'u32, 0x240ca1cc'u32,
  0x2de92c6f'u32, 0x4a7484aa'u32, 0x5cb0a9dc'u32, 0x76f988da'u32,
  0x983e5152'u32, 0xa831c66d'u32, 0xb00327c8'u32, 0xbf597fc7'u32,
  0xc6e00bf3'u32, 0xd5a79147'u32, 0x06ca6351'u32, 0x14292967'u32,
  0x27b70a85'u32, 0x2e1b2138'u32, 0x4d2c6dfc'u32, 0x53380d13'u32,
  0x650a7354'u32, 0x766a0abb'u32, 0x81c2c92e'u32, 0x92722c85'u32,
  0xa2bfe8a1'u32, 0xa81a664b'u32, 0xc24b8b70'u32, 0xc76c51a3'u32,
  0xd192e819'u32, 0xd6990624'u32, 0xf40e3585'u32, 0x106aa070'u32,
  0x19a4c116'u32, 0x1e376c08'u32, 0x2748774c'u32, 0x34b0bcb5'u32,
  0x391c0cb3'u32, 0x4ed8aa4a'u32, 0x5b9cca4f'u32, 0x682e6ff3'u32,
  0x748f82ee'u32, 0x78a5636f'u32, 0x84c87814'u32, 0x8cc70208'u32,
  0x90befffa'u32, 0xa4506ceb'u32, 0xbef9a3f7'u32, 0xc67178f2'u32]

func sha256Hex*(data: string): string =
  ## Lowercase hexadecimal digest of the supplied bytes.
  var h = [0x6a09e667'u32, 0xbb67ae85'u32, 0x3c6ef372'u32, 0xa54ff53a'u32,
    0x510e527f'u32, 0x9b05688c'u32, 0x1f83d9ab'u32, 0x5be0cd19'u32]
  var padded = data & '\x80'
  while padded.len mod 64 != 56: padded.add '\0'
  for i in countdown(7, 0): padded.add char((uint64(data.len)*8 shr (i*8)) and 255)
  template r(x, n: untyped): untyped = rotateRightBits(x, n)
  for start in countup(0, padded.high, 64):
    var w: array[64, uint32]
    for i in 0..<64:
      w[i div 4] = (w[i div 4] shl 8) or uint32(padded[start+i])
    for i in 16..<64:
      let x = w[i-15]
      let y = w[i-2]
      w[i] = w[i-16] + (r(x,7) xor r(x,18) xor (x shr 3)) + w[i-7] +
        (r(y,17) xor r(y,19) xor (y shr 10))
    var v = h
    for i in 0..<64:
      let a = v[0]
      let e = v[4]
      let t = v[7] + (r(e,6) xor r(e,11) xor r(e,25)) +
        ((e and v[5]) xor (not e and v[6])) + k[i] + w[i]
      let m = (a and v[1]) xor (a and v[2]) xor (v[1] and v[2])
      let next = [t + (r(a,2) xor r(a,13) xor r(a,22)) + m, a, v[1], v[2],
        v[3]+t, e, v[5], v[6]]
      v = next
    for i in 0..7: h[i] += v[i]
  for word in h: result.add word.toHex(8).toLowerAscii

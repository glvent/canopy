## ISO examples from OpenTUI qrcode.conformance.test.ts, c958ac5 (MIT).
import std/[unittest, os, strutils, json]
import canopy/ui/widgets/qrcode
import ../support/paths

suite "Model 2 QR codes":
  test "numeric, alphanumeric, Kanji, ECI and Reed-Solomon vectors":
    check segment("01234567",QrMode.Numeric).bits == "000000110001010110011000011"
    check segment("AC-42",QrMode.Alphanumeric).bits == "0011100111011100111001000010"
    check segment("点茗",QrMode.Kanji).bits == "01101100111111101010101010"
    check eci(9).bits == "00001001"
    check eci(128).bits == "1000000010000000"
    check eci(999999).bits == "110011110100001000111111"
    check encodeQr("01234567",boost = false,mask = 2).codewords == @[
      0x10,0x20,0x0c,0x56,0x61,0x80,0xec,0x11,0xec,0x11,0xec,0x11,0xec,0x11,0xec,0x11,
      0xa5,0x24,0xd4,0xc1,0xed,0x36,0xc7,0x87,0x2c,0x55]
  test "every module across versions, masks and levels":
    for row in parseFile(FixturesDir/"opentui"/"qr.json")["cases"]:
      let a = row["input"]
      let v = a["version"].getInt
      let q = encodeQr(a["text"].getStr,parseEnum[QrEcc](a["ecc"].getStr),false,
        a["mask"].getInt,v,v,false)
      for y,line in q.modules:
        var s = ""
        for bit in line: s.add (if bit: '1' else: '0')
        doAssert s == row["expected"][y].getStr, $v & " row " & $y & " " & s
  test "capacity, boost and quiet zone":
    for (v,ecc,n) in [(1,QrEcc.H,17),(10,QrEcc.Q,364),(40,QrEcc.L,7089)]:
      check encodeQr(repeat('1',n),ecc,false,0,v,v).version == v
      expect ValueError: discard encodeQr(repeat('1',n+1),ecc,false,0,v,v)
    let q = encodeQr("A",QrEcc.L)
    check q.ecc == QrEcc.H
    check q.halfBlocks[0] == spaces(29)
    check q.halfBlocks.len == 15
    check "0 0 29 29" in q.svg
    check segments("世界😀",1)[0].mode == QrMode.Eci

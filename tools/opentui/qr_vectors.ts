// Run with bun tools/opentui/qr_vectors.ts at the pinned OpenTUI checkout.
import {QRCode, ErrorCorrectionLevel} from "../../build/opentui-reference/packages/qrcode/src/lib/qrcode.ts"
import {execFileSync} from "node:child_process"
const rev = "c958ac51041445e0ba03ddfa9487d48846f948a5"
if (execFileSync("git",["-C","build/opentui-reference","rev-parse","HEAD"]).toString().trim() !== rev)
  throw Error("Unexpected OpenTUI revision")
const cases = []
for (const [text,version,ecc,mask] of [
  ["01234567",1,"M",2], ["AC-42",1,"Q",0], ["点茗",1,"L",5],
  ["canopy",3,"H",1], ["X",7,"Q",3], ["123",10,"M",4],
  ["V32",32,"L",6], ["40",40,"H",7], ["HELLO WORLD",1,"M",undefined]
] as const) {
  const qr = QRCode.encodeText(text, ErrorCorrectionLevel[ecc], {
    boostEcl:false, kanji:true, eciForUtf8:false, minVersion:version, maxVersion:version, mask
  })
  cases.push({input:{text,version,ecc,mask:mask??-1},expected:qr.toMatrix().map(r=>r.map(Number).join(""))})
}
await Bun.write("tests/fixtures/opentui/qr.json", JSON.stringify({
  schemaVersion:1, dependencies:{opentui:rev},cases
},null,2)+"\n")

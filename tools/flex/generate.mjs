// Yoga gentest inputs at 042f5013152eb81c1552dec945b88f7b95ca350f, MIT.
import fs from "node:fs"
import {execFileSync} from "node:child_process"
import Yoga from "../../build/flex/node_modules/yoga-layout/dist/src/index.js"

const revision = "042f5013152eb81c1552dec945b88f7b95ca350f"
if (execFileSync("git",["-C","build/yoga","rev-parse","HEAD"]).toString().trim() !== revision)
  throw Error("Unexpected Yoga revision")
const cases = []
for (const [file,count] of [["Flex",6],["JustifyContent",10],["AlignItems",4]]) {
  const source = fs.readFileSync("build/yoga/gentest/fixtures/YG"+file+"Test.html","utf8")
  for (const item of source.split(/\n\n/).slice(0,count)) {
    const name = item.match(/id="([^"]+)"/)[1]
    const input = []
    const nodes = []
    for (const [,style] of item.matchAll(/style="([^"]+)"/g)) {
      const node = Yoga.Node.create()
      const values = {}
      for (const rule of style.split(";").filter(x=>x.trim())) {
        const [key,value] = rule.split(":").map(x=>x.trim())
        const prop = key.replace(/-([a-z])/g, (_,s)=>s.toUpperCase())
        const prefix = {"flex-direction":"FLEX_DIRECTION","align-items":"ALIGN",
                        "justify-content":"JUSTIFY"}[key]
        values[prop] = prefix ? value : parseFloat(value)
        const arg = prefix ? Yoga[prefix+"_"+value.replaceAll("-","_").toUpperCase()] : values[prop]
        node["set"+prop[0].toUpperCase()+prop.slice(1)](arg)
      }
      input.push(values)
      if (nodes.length) nodes[0].insertChild(node,nodes.length-1)
      nodes.push(node)
    }
    nodes[0].calculateLayout()
    const expected = nodes.map(node=>{
      const {left,top,width,height} = node.getComputedLayout()
      return [left,top,width,height]
    })
    cases.push({name,input,expected})
    nodes[0].freeRecursive()
  }
}
fs.writeFileSync("tests/fixtures/yoga.json",JSON.stringify({
  schemaVersion:1, dependencies:{yoga:revision,"yoga-layout":"3.2.1"},cases
},null,2)+"\n")

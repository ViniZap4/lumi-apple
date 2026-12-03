// Regenerate: NODE_PATH=<lumi>/web-client/node_modules node gen-relative-positions.cjs > relative-positions.yjs.json
const Y = require('yjs')
let seed = 1234567
const rnd = () => { seed = (seed * 1103515245 + 12345) & 0x7fffffff; return seed / 0x7fffffff }
const hex = (u) => Buffer.from(u).toString('hex')
const pieces = ['a', 'bc', 'olá ', '😀', 'é', '\n', 'x😀y', '👩‍💻', 'ção', ' ']
const docs = []
function record(name, doc, stale) {
  const t = doc.getText('content')
  const s = t.toString()
  const positions = []
  for (let i = 0; i <= s.length + 1; i++) {
    const r = Y.createRelativePositionFromTypeIndex(t, i)
    positions.push({ index: i, json: JSON.parse(JSON.stringify(r)), bin: hex(Y.encodeRelativePosition(r)) })
  }
  const resolves = (stale || []).map(r => ({ json: JSON.parse(JSON.stringify(r)), expect: Y.createAbsolutePositionFromRelativePosition(r, doc).index }))
  docs.push({ name, update: hex(Y.encodeStateAsUpdate(doc)), text: s, positions, resolves })
}
{ const d = new Y.Doc(); d.clientID = 7; d.getText('content').insert(0, 'hello world'); record('simple', d) }
{ const d = new Y.Doc(); d.clientID = 9; record('empty', d) }
{ const d = new Y.Doc(); d.clientID = 11; const t = d.getText('content'); t.insert(0, 'a😀b é 👩‍💻 ção'); t.delete(1, 2); t.insert(3, '😀'); record('emoji-nfd', d) }
{ const d = new Y.Doc(); d.clientID = 8981624602592586; const t = d.getText('content'); t.insert(0, '# Comece aqui\n'); t.insert(2, 'X'); record('big-client', d) }
{ const d = new Y.Doc(); d.clientID = 5; const t = d.getText('content'); t.insert(0, 'bold text here'); t.format(0, 4, { bold: true }); record('format', d) }
for (let k = 0; k < 6; k++) {
  const ds = [0, 1, 2].map(j => { const d = new Y.Doc(); d.clientID = [3, 1000 + k, 4294967000 + k][j]; return d })
  const stale = []
  for (let round = 0; round < 30; round++) {
    for (const d of ds) {
      const t = d.getText('content')
      const ops = 1 + Math.floor(rnd() * 3)
      for (let o = 0; o < ops; o++) {
        const len = t.length
        if (len > 0 && rnd() < 0.35) {
          const at = Math.floor(rnd() * len); const n = Math.min(len - at, 1 + Math.floor(rnd() * 4))
          if (rnd() < 0.2 && stale.length < 12) stale.push(Y.createRelativePositionFromTypeIndex(t, at, rnd() < 0.5 ? 0 : -1))
          t.delete(at, n)
        } else {
          t.insert(Math.floor(rnd() * (len + 1)), pieces[Math.floor(rnd() * pieces.length)])
        }
      }
    }
    if (rnd() < 0.5) { // partial sync between a random pair
      const a = ds[Math.floor(rnd() * 3)], b = ds[Math.floor(rnd() * 3)]
      Y.applyUpdate(b, Y.encodeStateAsUpdate(a, Y.encodeStateVector(b)))
    }
  }
  for (const a of ds) for (const b of ds) Y.applyUpdate(b, Y.encodeStateAsUpdate(a, Y.encodeStateVector(b)))
  record('concurrent-' + k, ds[0], stale)
}
process.stdout.write(JSON.stringify({ generator: 'yjs ' + require('yjs/package.json').version, docs }, ))

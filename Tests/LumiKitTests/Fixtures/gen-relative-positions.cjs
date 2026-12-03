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
// Regression replays from the item-index fuzz (2026-12-03): a replica
// state, then remote updates in the order one replica received them. A
// delete range arriving before (part of) its items hit yrs 0.18's
// pending delete-set bug (CRDT protocol §15.2); the sequence is applied
// as is on the Swift side, the expectations come from Yjs.
const REPLAYS = {
 "pending-delete-straddle (fuzz seed 27)": [
  "0401d0ddaed10f00040107636f6e74656e74016112c7b8a1aa0e00010107636f6e74656e740181c7b8a1aa0e0006c1c7b8a1aa0e00c7b8a1aa0e010281c7b8a1aa0e060181c7b8a1aa0e0901c1c7b8a1aa0e09c7b8a1aa0e0a01c4c7b8a1aa0e0bc7b8a1aa0e0a016cc1c7b8a1aa0e0cc7b8a1aa0e0a02c1c7b8a1aa0e0ec7b8a1aa0e0a02c1c7b8a1aa0e06c7b8a1aa0e0902c186f08df50c01c7b8a1aa0e070281d0ddaed10f0002c1d0ddaed10f00c7b8a1aa0e150184c7b8a1aa0e16016f84c7b8a1aa0e18016c81c7b8a1aa0e1902c4c7b8a1aa0e18c7b8a1aa0e190120c4c7b8a1aa0e18c7b8a1aa0e1c01200b9ddcceea0d00c486f08df50c08c7b8a1aa0e0702c3a7c19ddcceea0d00c7b8a1aa0e0702c4c7b8a1aa0e09c7b8a1aa0e0b0365cc81c486f08df50c0186f08df50c0205c3a7c3a36fc49ddcceea0d02c7b8a1aa0e070161c4c7b8a1aa0e0ec7b8a1aa0e0f04c3a7c3a3c49ddcceea0d0ac7b8a1aa0e0f056ff09f9880c49ddcceea0d0a9ddcceea0d0b04f09f9880c486f08df50c099ddcceea0d080120c49ddcceea0d0a9ddcceea0d0e04f09f9880c486f08df50c1986f08df50c1b056f6cc3a1200e86f08df50c00c1c7b8a1aa0e00c7b8a1aa0e0102c486f08df50c01c7b8a1aa0e070178c186f08df50c02c7b8a1aa0e0706c19ddcceea0d02c7b8a1aa0e0701c186f08df50c0186f08df50c0201c486f08df50c0a86f08df50c02016cc486f08df50c0b86f08df50c0202c3a1c186f08df50c0c86f08df50c0201c186f08df50c0186f08df50c0a02c186f08df50c0c86f08df50c0d07c186f08df50c0186f08df50c0e02c186f08df50c0b86f08df50c0c01c486f08df50c0186f08df50c170161c486f08df50c1986f08df50c0c0365cc8104d0ddaed10f0100019ddcceea0d020008090a86f08df50c01001bc7b8a1aa0e01001c",
  "0001c7b8a1aa0e011e03",
  "0101c7b8a1aa0e1ec4c7b8a1aa0e18c7b8a1aa0e1d010a00",
  "0101c7b8a1aa0e1fc4c7b8a1aa0e1ec7b8a1aa0e1d04f09f988000"
 ],
 "pending-delete-retry (fuzz seed 23)": [
  "0306aee0ac8a0600010107636f6e74656e740284aee0ac8a0601050af09f988081aee0ac8a060402c181eee65e0181eee65e0202c4aee0ac8a060881eee65e02010a4481eee65e000120078b97cccc0200010107636f6e74656e740381aee0ac8a060102c181eee65e0581eee65e0101c18b97cccc020581eee65e0101c181eee65e0081eee65e0401c48b97cccc02058b97cccc02060123c18b97cccc02088b97cccc0206010881eee65e00010107636f6e74656e74018181eee65e00018181eee65e01018181eee65e0201c181eee65e0081eee65e0102c481eee65e0281eee65e0304f09f9880c48b97cccc02058b97cccc020804f09f988084aee0ac8a060604232323230381eee65e01000aaee0ac8a0601000b8b97cccc020200080901",
  "000281eee65e010001aee0ac8a06010901",
  "0101aee0ac8a060b84aee0ac8a060602232300",
  "0001aee0ac8a06010a03",
  "0101aee0ac8a060d84aee0ac8a060c0d78f09f91a9e2808df09f92bb7900",
  "01018b97cccc020a84aee0ac8a060304f09f988000",
  "00018b97cccc02010a02",
  "00018b97cccc02010801",
  "01018b97cccc020c848b97cccc020b010a00"
 ],
 "pending-delete-and-structs (fuzz seed 23)": [
  "03018bcdd2dd0d00040107636f6e74656e7406c3a7c3a36f0a01ad8f89be0c00010107636f6e74656e740202fbc19d910100040107636f6e74656e7403232320848bcdd2dd0d030365cc8102ad8f89be0c010002fbc19d9101010003",
  "01018bcdd2dd0d04c48bcdd2dd0d008bcdd2dd0d010365cc8100",
  "0101ad8f89be0c07c4ad8f89be0c04ad8f89be0c050365cc8100",
  "0101ad8f89be0c0284ad8f89be0c01010a00",
  "0001ad8f89be0c010203",
  "0101ad8f89be0c0384ad8f89be0c0204f09f988000",
  "00018bcdd2dd0d010103",
  "0101ad8f89be0c0584ad8f89be0c0404f09f988000"
 ]
}
for (const [name, sequence] of Object.entries(REPLAYS)) {
  const d = new Y.Doc()
  for (const u of sequence) Y.applyUpdate(d, Buffer.from(u, 'hex'))
  record(name, d)
  docs[docs.length - 1].sequence = sequence
}
process.stdout.write(JSON.stringify({ generator: 'yjs ' + require('yjs/package.json').version, docs }, ))

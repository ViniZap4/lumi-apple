// Regenerate: NODE_PATH=<lumi>/web-client/node_modules node gen-surrogate-updates.cjs > surrogate-updates.yjs.json
//
// Remote updates from a Yjs peer that cut inside a UTF-16 surrogate pair
// the replica holds whole (CRDT protocol §15.3). Yjs splits the pair
// locally into two U+FFFD halves (yjs#248); yrs 0.18 splits the stored
// string at a byte offset past the pair and its block lengths stop
// matching the content (panic on commit, abort across uniffi).
const Y = require('yjs')
const hex = (u) => Buffer.from(u).toString('hex')
const BASE = 'a\u{1F600}b\u{1F469}\u{200D}\u{1F4BB}c'
const base = new Y.Doc(); base.clientID = 7
base.getText('content').insert(0, BASE)
const baseUpdate = Y.encodeStateAsUpdate(base)
const cases = []
// safe: true when the update cuts no pair the replica holds whole.
const units = (s) => Array.from({ length: s.length }, (_, i) => s.charCodeAt(i))
function add(name, safe, edit) {
  const d = new Y.Doc(); d.clientID = 9
  Y.applyUpdate(d, baseUpdate)
  const sv = Y.encodeStateVector(d)
  edit(d.getText('content'))
  const update = Y.encodeStateAsUpdate(d, sv)
  // What a receiving Yjs peer holds, in either delivery order (the
  // author's own doc may keep a lone half in memory; the wire has U+FFFD).
  const a = new Y.Doc(); Y.applyUpdate(a, baseUpdate); Y.applyUpdate(a, update)
  const b = new Y.Doc(); Y.applyUpdate(b, update); Y.applyUpdate(b, baseUpdate)
  const text = a.getText('content').toString()
  if (text !== b.getText('content').toString()) throw new Error(name + ': order-dependent')
  const t = a.getText('content')
  const positions = []
  for (let i = 0; i <= text.length; i++) positions.push({ index: i, json: JSON.parse(JSON.stringify(Y.createRelativePositionFromTypeIndex(t, i))) })
  cases.push({ name, safe, update: hex(update), utf16: units(text), positions })
}
add('delete-low-half', false, t => t.delete(2, 1))
add('delete-high-half', false, t => t.delete(1, 1))
add('delete-low-half-and-next', false, t => t.delete(2, 2))
add('insert-between-halves', false, t => t.insert(2, 'X'))
// CodeMirror's DOM-change diff (findDiff) keeps the shared high half:
// 😀 → 😁 arrives as "replace the low half".
add('replace-low-half', false, t => { t.delete(2, 1); t.insert(2, '\uDE01') })
add('delete-inside-zwj-emoji', false, t => t.delete(5, 1))
add('delete-whole-pair', true, t => t.delete(1, 2))
add('insert-before-pair', true, t => t.insert(1, 'X'))
add('insert-after-pair', true, t => t.insert(3, '\u{1F600}'))
add('delete-across-pairs', true, t => t.delete(1, 5))
process.stdout.write(JSON.stringify({ generator: 'yjs ' + require('yjs/package.json').version, base: hex(baseUpdate), baseText: BASE, cases }))

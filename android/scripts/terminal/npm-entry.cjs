'use strict'
const fs = require('node:fs')
const path = require('node:path')
const prefix = path.join(process.env.HOME, '.moze-npm')
const bin = path.join(prefix, 'bin')
const links = path.join(prefix, 'commands')
const launcher = path.join(process.env.OMB_NATIVE_LIB_DIR, 'libmozeexec.so')
const cli = path.basename(__filename).includes('npx') ? 'npx' : 'npm'
process.on('exit', () => {
  try {
    fs.mkdirSync(links, {recursive:true})
    const wanted = new Set((fs.existsSync(bin) ? fs.readdirSync(bin) : []).filter(n =>
      !n.startsWith('.') && !['npm','npx','node','sh'].includes(n) && fs.existsSync(path.join(bin,n))))
    for (const name of fs.readdirSync(links)) {
      const dst = path.join(links,name)
      if (fs.lstatSync(dst).isSymbolicLink() && (!wanted.has(name) || fs.readlinkSync(dst)!==launcher)) fs.unlinkSync(dst)
    }
    for (const name of wanted) {
      try { fs.symlinkSync(launcher, path.join(links,name)) }
      catch (e) { if (e.code!=='EEXIST') throw e }
    }
  } catch (e) { console.error('Moze CLI links:', e.message); process.exitCode=1 }
})
process.argv[1] = path.join(__dirname,'bin',cli+'-cli.js')
require(process.argv[1])

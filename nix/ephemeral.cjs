// Upstream 0.15.9 exposes in-memory PageHost partitions but no CLI switch.
// Adapt only the audited bundle in this process, never the installed file.
const fs = require('node:fs');
const crypto = require('node:crypto');
const Module = require('node:module');
const path = require('node:path');
const file = path.join(process.env.TERMINAL_BROWSER_DIST_ROOT, 'browser/dist/main.js');
const bytes = fs.readFileSync(file);
if (crypto.createHash('sha256').update(bytes).digest('hex') !== '1461ebe466a8dea65712d5b97db7df09be2a2253e751ac7172b0ad0025d64b25')
  throw Error('Unsupported terminal-browser bundle for ephemeral sessions');
const source = bytes.toString();
const target = 'partition: tab2.partition ?? void 0,';
if (source.split(target).length !== 2) throw Error('Unexpected PageHost configuration');
const mod = new Module(file, module);
mod.filename = file;
mod.paths = Module._nodeModulePaths(path.dirname(file));
mod._compile(source.replace(target, 'partition: "rex-ephemeral", persist: false,'), file);

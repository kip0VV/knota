'use strict';
const {test} = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const crypto = require('node:crypto');
const {exportNotes} = require('../scripts/export-notes.cjs');

test('existing notes exporter ignores a bound library owner; source and export stay identical', t => {
  const temp = fs.mkdtempSync(path.join(os.tmpdir(), 'knota-profile-export-'));
  t.after(() => fs.rmSync(temp,{recursive:true,force:true}));
  const library = path.join(temp,'Library');
  fs.mkdirSync(library);
  const note = path.join(library,'Учёба.md');
  const source = '# Определение\n\nТекст в Markdown.\n';
  fs.writeFileSync(note,source);
  const before = exportNotes(library,path.join(temp,'Before'));
  const owner = crypto.randomUUID();
  fs.mkdirSync(path.join(library,'.simplenotes'));
  fs.writeFileSync(path.join(library,'.simplenotes','profile-owner.json'),JSON.stringify({
    schemaVersion:1,profileID:owner,libraryID:crypto.randomUUID(),migrationID:crypto.randomUUID()
  }));
  const after = exportNotes(library,path.join(temp,'After'));
  assert.deepEqual(after,before);
  assert.equal(after.noteCount,1);
  assert.equal(fs.readFileSync(note,'utf8'),source);
  for (const name of ['index.html','manifest.json']) {
    assert.equal(fs.readFileSync(path.join(temp,'Before',name),'utf8'),fs.readFileSync(path.join(temp,'After',name),'utf8'));
    assert.equal(fs.readFileSync(path.join(temp,'After',name),'utf8').includes(owner),false);
  }
});

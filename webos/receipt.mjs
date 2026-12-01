import {execFileSync} from 'node:child_process';
import {createHash} from 'node:crypto';
import {readdir, readFile, writeFile} from 'node:fs/promises';
import {join} from 'node:path';
import {fileURLToPath} from 'node:url';

const root = new URL('../',import.meta.url);
process.chdir(fileURLToPath(root));
const git = (...args) => execFileSync('git',args,{encoding:'utf8'}).trim();
if (git('status','--porcelain')) throw Error('Commit the app sources before packaging.');
const sha = bytes => createHash('sha256').update(bytes).digest('hex');
const files = [];
async function inventory(folder) {
  for (const item of await readdir(join('dist',folder),{withFileTypes:true})) {
    const path = join(folder,item.name);
    if (path === 'component-build.json') continue;
    if (item.isDirectory()) await inventory(path);
    else if (item.isFile()) {
      const bytes = await readFile(join('dist',path));
      files.push({path,bytes:bytes.length,sha256:sha(bytes)});
    } else throw Error('Unexpected package entry ' + path);
  }
}
await inventory('');
files.sort((a,b) => a.path<b.path ? -1 : a.path>b.path ? 1 : 0);
for (const name of ['LICENSE','lucide-LICENSE','qrcode-generator-NOTICE','rust-dependencies.txt']) {
  const path = 'legal/'+name;
  if (files.find(file=>file.path===path)?.sha256 !== sha(await readFile(join('public',path)))) {
    throw Error('Missing or changed notice '+name);
  }
}
const {id} = JSON.parse(await readFile('webos/app.json'));
await writeFile('dist/component-build.json',JSON.stringify({component:id,sourceCommit:git('rev-parse','HEAD'),
  sourceTree:git('rev-parse','HEAD^{tree}'),lockSHA256:sha(await readFile('package-lock.json')),
  cargoLockSHA256:sha(await readFile('craft/Cargo.lock')),files},null,2));

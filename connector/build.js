import {execFileSync} from 'node:child_process';
import {copyFileSync, mkdirSync, readFileSync, rmSync, writeFileSync} from 'node:fs';
import {fileURLToPath} from 'node:url';
import {join} from 'node:path';

const root = fileURLToPath(new URL('../', import.meta.url));
const src = join(root, 'connector', 'src');
const output = join(root, 'app', 'build', 'connector');
for (const browser of ['chrome', 'firefox']) {
  const dir = join(output, browser);
  mkdirSync(join(dir, 'icons'), {recursive: true});
  const manifest = JSON.parse(readFileSync(join(src, 'manifest.json'), 'utf8'));
  if (browser === 'firefox') {
    manifest.background = {scripts: ['background.js'], type: 'module'};
    // Firefox's built-in PDF viewer does not allow a content script. Request
    // just the active site, on demand, when it also blocks a background fetch.
    manifest.optional_host_permissions = ['http://*/*', 'https://*/*'];
    manifest.browser_specific_settings = {
      gecko: {
        id: 'connector@paste.local',
        strict_min_version: '142.0',
        data_collection_permissions: {required: ['none']},
      },
    };
  }
  writeFileSync(join(dir, 'manifest.json'), JSON.stringify(manifest, null, 2) + '\n');
  copyFileSync(join(root, 'LICENSE'), join(dir, 'LICENSE'));
  const files = ['background.js', 'capture.js', 'popup.html', 'popup.css', 'popup.js'];
  for (const file of files) copyFileSync(join(src, file), join(dir, file));
  for (const [size, name] of Object.entries(manifest.icons)) {
    execFileSync('gdk-pixbuf-thumbnailer', ['--size', size, join(root, 'app/branding/paste_icon.svg'), join(dir, name)]);
  }
  const zip = join(output, 'paste-connector-' + browser + '.zip');
  rmSync(zip, {force:true});
  execFileSync('zip', ['-q', '-X', zip, 'manifest.json', 'LICENSE', ...files, ...Object.values(manifest.icons)], {cwd:dir});
  console.log(zip);
}

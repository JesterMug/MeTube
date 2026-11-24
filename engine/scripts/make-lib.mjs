// Turns youtubei.js's self-contained browser bundle (an ES module) into a classic script that
// JavaScriptCore can evaluate: the whole bundle runs inside a function and its exports land on
// globalThis.__youtubei. The app does the same conversion (EngineLibrary.swift) when it downloads
// a newer youtubei.js from npm by itself, so both paths must stay in step.
import { readFile, writeFile } from 'node:fs/promises';

const pkg = JSON.parse(await readFile(new URL('../node_modules/youtubei.js/package.json', import.meta.url), 'utf8'));
const bundle = await readFile(new URL('../node_modules/youtubei.js/bundle/browser.js', import.meta.url), 'utf8');

export function toClassicScript(source, version) {
  const start = source.lastIndexOf('\nexport {');
  if (start < 0) throw new Error('export block not found');
  const end = source.indexOf('};', start);
  const entries = source.slice(start + '\nexport {'.length, end).split(',').map((s) => s.trim()).filter(Boolean);
  const props = entries.map((entry) => {
    const [local, exported = local] = entry.split(/\s+as\s+/);
    return exported === 'default' ? null : `${JSON.stringify(exported)}: ${local}`;
  }).filter(Boolean);
  const body = source.slice(0, start) + source.slice(end + 2).replace(/\/\/# sourceMappingURL=.*$/m, '');
  return `// youtubei.js ${version}\n(function () {\n${body}\nglobalThis.__youtubei = { ${props.join(', ')}, version: ${JSON.stringify(version)} };\n})();\n`;
}

const out = new URL('../../MeTube/Resources/youtubei.js', import.meta.url);
await writeFile(out, toClassicScript(bundle, pkg.version));
console.log(`youtubei.js ${pkg.version} → MeTube/Resources/youtubei.js`);

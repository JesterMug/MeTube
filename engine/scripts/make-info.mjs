// Writes engine-info.json next to the built engine: which revision of the engine this is (newer
// numbers win) and which interface it speaks to the app (`api`). The app ships one copy, and the
// Apple-hosted engine pack carries its own (scripts/make-engine-pack.sh); the app runs the pack's
// engine only when it speaks the same interface and is newer (EnginePack.swift).
// Bump API when engine.js's calls or answers change in a way an older app couldn't follow.
import { writeFile } from 'node:fs/promises';

const API = 1;
const now = new Date();
const pad = (n) => String(n).padStart(2, '0');
const revision = Number(`${now.getUTCFullYear()}${pad(now.getUTCMonth() + 1)}${pad(now.getUTCDate())}${pad(now.getUTCHours())}${pad(now.getUTCMinutes())}`);
await writeFile(new URL('../../MeTube/Resources/engine-info.json', import.meta.url), `${JSON.stringify({ revision, api: API })}\n`);
console.log(`engine revision ${revision} (interface ${API}) → MeTube/Resources/engine-info.json`);

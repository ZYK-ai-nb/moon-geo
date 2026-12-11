// Build from the current checkout. Packaged CLI users load a fixed CJS file.
import {runFile} from './geojson-file.mjs';
import { spawnSync } from 'node:child_process';
import { createRequire } from 'node:module';
import { dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = resolve(dirname(fileURLToPath(import.meta.url)), '..');

runFile(() => {
  const build = spawnSync('moon', ['build', 'app', '--target', 'js', '--release', '--deny-warn', '--target-dir', 'work/cli-build'], { cwd: root, encoding: 'utf8' });
  if (build.error) throw build.error;
  if (build.status !== 0) throw new Error(build.stderr || build.stdout || 'MoonBit build failed');
  const { run } = createRequire(import.meta.url)(resolve(root, 'work/cli-build/js/release/build/app/app.js'));
  return run;
});

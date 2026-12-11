// Node handles file I/O only. Parsing, geometry, updates and queries run in MoonBit.
import { readFileSync, writeFileSync, statSync, renameSync, unlinkSync, openSync, closeSync } from 'node:fs';
import { randomUUID } from 'node:crypto';
import { spawnSync } from 'node:child_process';
import { createRequire } from 'node:module';
import { dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const [input, output] = process.argv.slice(2);
if (!input || process.argv.length > 4) {
  console.error('Usage: node scripts/query_geojson.mjs request.json [output.json]');
  process.exit(2);
}

function writeReport(path, text) {
  // Complete the write before replacing a previous report. A failed build,
  // decode or write must not leave a partial JSON document at the target.
  const tmp = resolve(dirname(path), '.moongeo-' + randomUUID() + '.tmp');
  const fd = openSync(tmp, 'wx', 0o600);
  let committed = false;
  try {
    try {
      writeFileSync(fd, text);
    } finally {
      closeSync(fd);
    }
    renameSync(tmp, path);
    committed = true;
  } finally {
    if (!committed) unlinkSync(tmp);
  }
}

try {
  const source = resolve(input);
  const destination = output === undefined ? undefined : resolve(output);
  if (destination) {
    const src = statSync(source, { bigint: true });
    const dst = statSync(destination, { bigint: true, throwIfNoEntry: false });
    if (dst && src.dev === dst.dev && src.ino === dst.ino) {
      throw new Error('Input and output refer to the same file');
    }
    if (dst && !dst.isFile()) throw new Error('Output must be a regular file');
  }
  const bytes = readFileSync(source);
  let request;
  try {
    request = new TextDecoder('utf-8', { fatal: true }).decode(bytes);
  } catch {
    throw new Error('Request is not valid UTF-8');
  }
  const build = spawnSync('moon', ['build', 'app', '--target', 'js', '--release', '--deny-warn', '--target-dir', 'work/cli-build'], { cwd: root, encoding: 'utf8' });
  if (build.error) throw build.error;
  if (build.status !== 0) throw new Error(build.stderr || build.stdout || 'MoonBit build failed');
  const { run } = createRequire(import.meta.url)(resolve(root, 'work/cli-build/js/release/build/app/app.js'));
  // Inspect only workflow status in JS. Re-serializing the parsed object
  // would round large integer properties of joined customer features.
  const text = run(request) + '\n';
  const report = JSON.parse(text);
  if (destination) writeReport(destination, text);
  else process.stdout.write(text);
  if (!report.ok || report.invariant_errors.length || report.results.some(result => !result.ok)) process.exitCode = 1;
} catch (error) {
  console.error(String(error.message || error));
  process.exitCode = 1;
}

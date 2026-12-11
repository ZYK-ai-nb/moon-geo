// Both the source launcher and the standalone CLI feed raw UTF-8 to MoonBit.
import { readFileSync, writeFileSync, statSync, fstatSync, renameSync, unlinkSync, openSync, closeSync } from 'node:fs';
import { randomUUID } from 'node:crypto';
import { dirname, resolve } from 'node:path';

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

function readRequest(path, destination) {
  if (!statSync(path).isFile()) throw new Error('Input must be a regular file');
  const fd = openSync(path, 'r');
  try {
    const src = fstatSync(fd, {bigint:true});
    if (!src.isFile()) throw new Error('Input must be a regular file');
    if (destination) {
      const dst = statSync(destination, {bigint:true, throwIfNoEntry:false});
      if (dst && src.dev === dst.dev && src.ino === dst.ino) {
        throw new Error('Input and output refer to the same file');
      }
      if (dst && !dst.isFile()) throw new Error('Output must be a regular file');
    }
    const bytes = readFileSync(fd);
    const after = fstatSync(fd, {bigint:true});
    if (BigInt(bytes.length) !== src.size || src.size !== after.size || src.mtimeNs !== after.mtimeNs) {
      throw new Error('Input changed while reading');
    }
    try {
      return new TextDecoder('utf-8', {fatal:true}).decode(bytes);
    } catch {
      throw new Error('Request is not valid UTF-8');
    }
  } finally {
    closeSync(fd);
  }
}

export function runFile(load) {
  const [input, output] = process.argv.slice(2);
  if (!input || output === '' || process.argv.length > 4) {
    console.error('Usage: node scripts/query_geojson.mjs request.json [output.json]');
    process.exitCode = 2;
    return;
  }
  try {
    const destination = output === undefined ? undefined : resolve(output);
    const request = readRequest(resolve(input), destination);
    const run = load();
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
}

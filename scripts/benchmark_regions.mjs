// Offline public-API benchmark. Compile a fresh MoonBit JS consumer before timing.
import {strict as assert} from 'node:assert';
import {execFileSync} from 'node:child_process';
import {createHash} from 'node:crypto';
import {copyFileSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, writeFileSync} from 'node:fs';
import {arch, cpus, platform} from 'node:os';
import {dirname, join} from 'node:path';
import {performance} from 'node:perf_hooks';
import {fileURLToPath, pathToFileURL} from 'node:url';

const root = dirname(dirname(fileURLToPath(import.meta.url)));
const quick = process.argv[2] === '--quick';
assert.ok(process.argv.length === (quick ? 3 : 2), 'Usage: node scripts/benchmark_regions.mjs [--quick]');
const work = join(root, 'work', 'benchmarks');
mkdirSync(work, {recursive:true});
const dir = mkdtempSync(join(work, 'run-'));
const bench = join(dir, 'probe');
mkdirSync(bench);
const digest = createHash('sha256');
function copy(source, destination) {
  copyFileSync(join(root, source), destination);
  digest.update(source).update('\0').update(readFileSync(destination, 'utf8').replaceAll('\r\n','\n')).update('\0');
}
for (const name of readdirSync(root).sort()) {
  if (name === 'moon.mod' || name === 'moon.pkg' || (name.endsWith('.mbt') && !/_(wb)?test\.mbt$/.test(name))) {
    copy(name, join(dir, name));
  }
}
copy('testdata/benchmark/regions.mbt', join(bench, 'regions.mbt'));
writeFileSync(join(bench, 'moon.pkg'), [
  'import { "ZYK-ai-nb/moon-geo" @geo }',
  'pkgtype(kind: "foreign_library")',
  'supported_targets = "js"',
  'options(link: { "js": { "format": "esm" } })',
].join('\n') + '\n');
const moon = (...args) => execFileSync('moon', args, {cwd:dir, encoding:'utf8'});
const compiler = moon('version','--all').split(/\r?\n/).find(line => line.startsWith('moonc '))?.split(' ')[1];
moon('build','probe','--target','js','--release','--deny-warn');
writeFileSync(join(dir,'package.json'), '{"type":"module"}\n');
const api = await import(pathToFileURL(join(dir, '_build/js/release/build/probe/probe.js')).href);

const trials = quick ? 3 : 7;
const targetMs = quick ? 2 : 15;
const cycles = quick ? 1 : 8;
function median(xs) {
  return [...xs].sort((a,b) => a-b)[Math.floor(xs.length/2)];
}
function sample(fn, repeats, expected) {
  let total = 0;
  const start = performance.now();
  for (let n=0; n<repeats; n++) total += fn();
  const elapsed = performance.now() - start;
  assert.equal(total, expected * repeats);
  return elapsed;
}
function calibrate(fn, expected) {
  let n = 1;
  while (sample(fn, n, expected) < targetMs && n < 1024) n *= 2;
  return n;
}
function measure(n, stacked) {
  const scene = api.prepare(n, stacked);
  const start = performance.now();
  api.build(scene);
  const buildMs = performance.now() - start;
  let revision = n;
  const check = shifted => JSON.parse(api.verify(scene, shifted, revision));
  const initial = check(false);
  const updateMs = [];
  for (let i=0; i<trials+2; i++) {
    const begin = performance.now();
    for (let cycle=0; cycle<cycles; cycle++) {
      api.move(scene,true);
      api.move(scene,false);
    }
    const elapsed = performance.now() - begin;
    revision += 64 * cycles;
    if (i >= 2) updateMs.push(elapsed / cycles);
  }
  assert.equal(check(false).hits,initial.hits);
  api.move(scene,true);
  revision += 32;
  const moved = check(true);
  assert.equal(moved.points,128);
  const tests = ['indexed','linear'].map(name => {
    const fn = () => api[name](scene);
    for (let round=0; round<2; round++) sample(fn,1,moved.hits);
    return {name,fn,repeats:calibrate(fn,moved.hits),times:[]};
  });
  for (let round=0; round<trials; round++) {
    if (round) tests.reverse();
    for (const test of tests) {
      test.times.push(sample(test.fn,test.repeats,moved.hits) / test.repeats);
    }
  }
  assert.deepEqual(check(true), moved);
  const [indexed, linear] = ['indexed','linear'].map(name => tests.find(t=>t.name === name));
  const row = {
    layout:stacked ? 'stacked' : 'grid', regions:n, initial, moved, buildMs,
    updateMsPer64:median(updateMs), indexMs:median(indexed.times), scanMs:median(linear.times),
    indexPasses:indexed.repeats, scanPasses:linear.repeats,
    samplesMs:{update64:updateMs,index:indexed.times,scan:linear.times},
  };
  console.log(row.layout, n, 'regions | 128 points | index',row.indexMs.toFixed(3),
    'ms | scan',row.scanMs.toFixed(3),'ms | 64 replacements',row.updateMsPer64.toFixed(3),'ms');
  return row;
}
const cases = quick ? [[1000,false],[1000,true]] : [[1000,false],[10000,false],[100000,false],[1000,true]];
// Exercise insert and replace on a throwaway index before the first measured build.
const warm = api.prepare(5000,false);
api.build(warm);
for (let i=0; i<32; i++) api.move(warm, i % 2 === 0);
api.verify(warm, false, 5000 + 32 * 32);
const result = {
  compiler, node:process.version, platform:platform(), arch:arch(), cpu:cpus()[0]?.model.trim(),
  sourceSha256:digest.digest('hex'), trials, targetMs, cycles, rows:cases.map(args=>measure(...args)),
};
const output = join(dir,'summary.json');
writeFileSync(output,JSON.stringify(result, (key,v)=>typeof v === 'number' ? +v.toFixed(6) : v,2)+'\n');
console.log('All exact-ID checks passed. Raw timings:',output);

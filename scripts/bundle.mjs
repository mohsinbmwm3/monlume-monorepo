// Local bundle check (esbuild). The deploy build is done by `sam build` (esbuild metadata in template.yaml).
import { build } from 'esbuild';

const result = await build({
  entryPoints: ['src/handler.ts', 'src/purge-handler.ts'],
  bundle: true,
  platform: 'node',
  target: 'node24',
  format: 'esm',
  outdir: 'dist',
  outExtension: { '.js': '.mjs' },
  banner: { js: "import { createRequire } from 'module'; const require = createRequire(import.meta.url);" },
  metafile: true,
  logLevel: 'warning',
});
const bad = Object.keys(result.metafile.inputs).filter((p) => p.startsWith('src/local/') || p.startsWith('tests/'));
if (bad.length > 0) {
  console.error('FAIL: local/test code leaked into the Lambda bundle:', bad);
  process.exit(1);
}
for (const [f, o] of Object.entries(result.metafile.outputs)) console.log(`bundle ok: ${f} ${(o.bytes / 1024).toFixed(0)} KiB`);
console.log('no src/local or tests code included');

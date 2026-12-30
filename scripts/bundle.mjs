// Local bundle check (esbuild). The deploy build is done by `sam build` (esbuild metadata in template.yaml).
import { build } from 'esbuild';

const result = await build({
  entryPoints: ['src/handler.ts'],
  bundle: true,
  platform: 'node',
  target: 'node24',
  format: 'esm',
  outfile: 'dist/handler.mjs',
  banner: { js: "import { createRequire } from 'module'; const require = createRequire(import.meta.url);" },
  metafile: true,
  logLevel: 'warning',
});
const bad = Object.keys(result.metafile.inputs).filter((p) => p.startsWith('src/local/') || p.startsWith('tests/'));
if (bad.length > 0) {
  console.error('FAIL: local/test code leaked into the Lambda bundle:', bad);
  process.exit(1);
}
const bytes = Object.values(result.metafile.outputs)[0].bytes;
console.log(`bundle ok: dist/handler.mjs ${(bytes / 1024).toFixed(0)} KiB; no src/local or tests code included`);

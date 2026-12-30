// Pins every packaged Lambda artifact to an immutable S3 object version.
// Input: JSON template from `sam package --use-json`. Output: same template with CodeUri as {Bucket, Key, Version}.
import { execFileSync } from 'node:child_process';
import { readFileSync, writeFileSync } from 'node:fs';

/** Pure: rewrites s3:// CodeUri values using lookup(bucket,key) -> versionId. Returns the pinned list. */
export function pinTemplate(doc, lookup) {
  const pinned = [];
  for (const [name, r] of Object.entries(doc.Resources ?? {})) {
    if (r.Type !== 'AWS::Serverless::Function') continue;
    const uri = r.Properties?.CodeUri;
    if (typeof uri !== 'string' || !uri.startsWith('s3://')) throw new Error(`${name}: CodeUri is not an uploaded s3:// artifact (got ${typeof uri === 'string' ? uri : typeof uri}); run sam package first`);
    const [, , bucket, ...rest] = uri.split('/');
    const key = rest.join('/');
    const version = lookup(bucket, key);
    if (!version || version === 'null') throw new Error(`${name}: ${uri} has no S3 version id; the artifact bucket must have versioning enabled`);
    r.Properties.CodeUri = { Bucket: bucket, Key: key, Version: version };
    pinned.push({ function: name, bucket, key, version });
  }
  if (pinned.length === 0) throw new Error('no Lambda artifacts found to pin');
  return pinned;
}

const awsLookup = (bucket, key) =>
  JSON.parse(execFileSync('aws', ['s3api', 'head-object', '--bucket', bucket, '--key', key, '--output', 'json'], { encoding: 'utf8' })).VersionId;

if (import.meta.url === `file://${process.argv[1]}`) {
  const [input, output, manifest] = process.argv.slice(2);
  if (!input || !output || !manifest) throw new Error('usage: pin-artifacts.mjs <packaged.json> <pinned.json> <artifacts-manifest.json>');
  const doc = JSON.parse(readFileSync(input, 'utf8'));
  const pinned = pinTemplate(doc, awsLookup);
  writeFileSync(output, JSON.stringify(doc));
  writeFileSync(manifest, JSON.stringify(pinned, null, 2));
  for (const p of pinned) console.log(`pinned ${p.function}: s3://${p.bucket}/${p.key}?versionId=${p.version}`);
}

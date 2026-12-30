import { writeFileSync } from 'node:fs';
import { authorizationMatrix } from './authz-matrix.js';

writeFileSync(new URL('../docs/AUTHORIZATION_MATRIX.md', import.meta.url), authorizationMatrix());
console.log('wrote docs/AUTHORIZATION_MATRIX.md');

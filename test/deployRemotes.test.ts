import { spawnSync } from 'node:child_process';
import { chmodSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { afterAll, describe, expect, it } from 'vitest';

// scripts/deploy-remotes.sh fans one bundle out to every remote Mac. The real
// per-host step (scripts/deploy-remote.sh) needs SSH, so the tests swap it for a
// stub via PD_DEPLOY_REMOTE: no network, no machine state.
const ROOT = join(dirname(fileURLToPath(import.meta.url)), '..');
const SCRIPT = join(ROOT, 'scripts', 'deploy-remotes.sh');

const tmp = mkdtempSync(join(tmpdir(), 'pd-remotes-'));
afterAll(() => rmSync(tmp, { recursive: true, force: true }));

const LOG = join(tmp, 'calls.log');
const STUB = join(tmp, 'stub.sh');
// ok-* succeeds, down-* is unreachable (exit 3), broken-* fails mid-deploy (exit 1).
writeFileSync(
  STUB,
  `#!/usr/bin/env bash
echo "$*" >> "${LOG}"
case "$1" in
  ok-*) exit 0 ;;
  down-*) exit 3 ;;
  *) exit 1 ;;
esac
`,
);
chmodSync(STUB, 0o755);

function run(args: string[], env: Record<string, string> = {}) {
  writeFileSync(LOG, '');
  const r = spawnSync('bash', [SCRIPT, ...args], {
    encoding: 'utf8',
    env: { ...process.env, PD_DEPLOY_REMOTE: STUB, PD_LOCK_HELD: '1', ...env },
  });
  return { code: r.status, out: r.stdout + r.stderr, calls: readFileSync(LOG, 'utf8').trim().split('\n').filter(Boolean) };
}

describe('deploy-remotes.sh', () => {
  it('deploys to every host even when earlier ones fail, and reports each one', () => {
    const r = run(['--no-build', 'down-a', 'broken-b', 'ok-c']);
    expect(r.calls).toEqual(['down-a --no-build', 'broken-b --no-build', 'ok-c --no-build']);
    expect(r.out).toMatch(/✗ down-a\s+unreachable/);
    expect(r.out).toMatch(/✗ broken-b\s+FAILED/);
    expect(r.out).toMatch(/✓ ok-c\s+deployed/);
    expect(r.code).toBe(1);
  });

  it('exits 0 with a summary when every host succeeds', () => {
    const r = run(['--no-build', 'ok-a', 'ok-b']);
    expect(r.code).toBe(0);
    expect(r.out).toMatch(/✓ ok-a\s+deployed/);
    expect(r.out).toMatch(/✓ ok-b\s+deployed/);
  });

  it('reads the host list from the remotes file when no host is given', () => {
    const list = join(tmp, 'remotes.txt');
    writeFileSync(list, '# the fleet\nok-one\n\n  ok-two  # trailing comment\n');
    const r = run(['--no-build'], { PD_REMOTES_FILE: list });
    expect(r.calls).toEqual(['ok-one --no-build', 'ok-two --no-build']);
    expect(r.code).toBe(0);
  });

  it('puts the local install result at the top of the summary', () => {
    const r = run(['--no-build', 'ok-a'], { PD_LOCAL_RESULT: 'installed 9.9.9' });
    expect(r.out).toMatch(/✓ this Mac\s+installed 9\.9\.9/);
  });

  it('refuses an empty host list instead of reporting success', () => {
    const list = join(tmp, 'empty.txt');
    writeFileSync(list, '# nothing here\n');
    const r = run(['--no-build'], { PD_REMOTES_FILE: list });
    expect(r.code).not.toBe(0);
    expect(r.calls).toEqual([]);
  });
});

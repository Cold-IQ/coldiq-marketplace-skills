import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { chmodSync, existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { test } from 'node:test'

const script = readFileSync(new URL('../install.sh', import.meta.url), 'utf8')

test('curl | bash configures the agents after a child process that reads all of stdin', () => {
  const home = mkdtempSync(join(tmpdir(), 'coldiq-install-'))
  try {
    const bin = join(home, 'bin')
    mkdirSync(bin)
    mkdirSync(join(home, '.cursor'))
    mkdirSync(join(home, '.codeium', 'windsurf'), { recursive: true })
    // The real skills CLI drains stdin. No other agent CLI and no network call.
    writeFileSync(join(bin, 'npx'), '#!/bin/sh\ncat >/dev/null\n')
    writeFileSync(join(bin, 'curl'), '#!/bin/sh\nexit 1\n')
    for (const name of ['claude', 'codex']) writeFileSync(join(bin, name), '#!/bin/sh\nexit 1\n')
    for (const name of ['npx', 'curl', 'claude', 'codex']) chmodSync(join(bin, name), 0o755)

    const run = spawnSync('bash', [], { input: script, encoding: 'utf8', env: { HOME: home, PATH: `${bin}:${process.env.PATH}` } })

    assert.equal(run.status, 0, run.stderr)
    assert.ok(existsSync(join(home, '.cursor', 'mcp.json')))
    assert.ok(existsSync(join(home, '.codeium', 'windsurf', 'mcp_config.json')), 'Windsurf was skipped')
    assert.match(run.stdout, /ColdIQ is ready/)
  } finally {
    rmSync(home, { recursive: true, force: true })
  }
})

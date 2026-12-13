'use strict';

const fs = require('fs');
const os = require('os');
const path = require('path');
const test = require('node:test');
const assert = require('node:assert/strict');
const {
  AdminGateway,
  InMemoryStateStore,
  FileStateStore,
  hashSecretScrypt,
} = require('../src/gateway');
const { createNodeHttpServer } = require('../src/server');

function makeTestGateway(opts = {}) {
  let now = opts.startTimeMs || 1765350000000;
  const store = opts.store || new InMemoryStateStore(opts.initialState);
  const gw = new AdminGateway({
    store,
    hmacSecret: 'test-hmac-secret-0123456789abcdef',
    nowFn: () => now,
    maxFailedAttempts: 3,
    lockoutSeconds: 120,
    tokenTtlSeconds: 600,
  });
  return {
    gw,
    store,
    advanceSeconds: (s) => { now += s * 1000; },
  };
}

test('One-time shared 6-digit PIN setup is atomic under race, preserves leading zeroes, and blocks unauth writes', async () => {
  const { gw } = makeTestGateway();

  const st = await gw.handle({ method: 'GET', path: '/admin/status' });
  assert.equal(st.status, 200);
  assert.equal(st.body.configured, false);
  assert.equal(st.body.authMode, 'unconfigured');
  assert.equal(st.body.passwordVersion, 0);

  const noAuth = await gw.handle({
    method: 'POST',
    path: '/admin/versions',
    body: { version: '9.9.9', url: 'https://example.com/a.apk' },
  });
  assert.equal(noAuth.status, 403);

  // Reject non-6-digit or numeric coercion attempts
  const badPin = await gw.handle({
    method: 'POST',
    path: '/admin/setup-pin',
    body: { pin: '12345' },
  });
  assert.equal(badPin.status, 400);

  // Simultaneous setup with leading-zero PIN vs racer
  const [resA, resB] = await Promise.all([
    gw.handle({ method: 'POST', path: '/admin/setup-pin', body: { pin: '004219' } }),
    gw.handle({ method: 'POST', path: '/admin/setup-pin', body: { pin: '998877' } }),
  ]);
  const statuses = [resA.status, resB.status].sort((a, b) => a - b);
  assert.deepEqual(statuses, [201, 409]);

  // Verify the winning credential cannot be hijacked via second setup call
  const hijack = await gw.handle({
    method: 'POST',
    path: '/admin/setup',
    body: { pin: '111222' },
  });
  assert.equal(hijack.status, 409);

  // Verify leading zeroes preserved for winner
  const winnerPin = resA.status === 201 ? '004219' : '998877';
  const strippedPin = winnerPin.replace(/^0+/, '');
  if (strippedPin !== winnerPin) {
    const strippedTry = await gw.handle({
      method: 'POST',
      path: '/admin/login',
      body: { pin: strippedPin },
    });
    assert.equal(strippedTry.status, 400);
  }
  const okLogin = await gw.handle({
    method: 'POST',
    path: '/admin/login',
    body: { pin: winnerPin },
  });
  assert.equal(okLogin.status, 200);
});

test('Shared 6-digit PIN works across two installs, rate limit persists across restarts and devices, and rotation invalidates old PIN & sessions', async () => {
  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), 'luna-gw-pin-'));
  const storePath = path.join(tmpDir, 'state.json');
  let now = 1765350000000;
  try {
    const gw1 = new AdminGateway({
      store: new FileStateStore(storePath),
      hmacSecret: 'test-hmac-secret-0123456789abcdef',
      nowFn: () => now,
      maxFailedAttempts: 3,
      lockoutSeconds: 120,
      tokenTtlSeconds: 600,
    });

    const setupRes = await gw1.handle({
      method: 'POST',
      path: '/admin/setup-pin',
      body: { pin: '083142' },
    });
    assert.equal(setupRes.status, 201);

    const server1 = createNodeHttpServer(gw1);
    await new Promise((r) => server1.listen(0, '127.0.0.1', r));
    const url1 = `http://127.0.0.1:${server1.address().port}`;
    let tokenA = '';
    let tokenB = '';
    try {
      const [rA, rB] = await Promise.all([
        fetch(`${url1}/admin/login`, {
          method: 'POST',
          headers: { 'content-type': 'application/json' },
          body: JSON.stringify({ pin: '083142', deviceId: 'installA' }),
        }),
        fetch(`${url1}/admin/login`, {
          method: 'POST',
          headers: { 'content-type': 'application/json' },
          body: JSON.stringify({ pin: '083142', deviceId: 'installB' }),
        }),
      ]);
      assert.equal(rA.status, 200);
      assert.equal(rB.status, 200);
      tokenA = (await rA.json()).adminToken;
      tokenB = (await rB.json()).adminToken;

      // 3 wrong attempts trigger 429 lockout
      for (let i = 0; i < 3; i++) {
        await fetch(`${url1}/admin/login`, {
          method: 'POST',
          headers: { 'content-type': 'application/json' },
          body: JSON.stringify({ pin: '111111', deviceId: `attacker_${i}` }),
        });
      }
    } finally {
      await new Promise((r) => server1.close(r));
    }

    // Restart gateway from persisted FileStateStore: cooldown STILL holds!
    const gw2 = new AdminGateway({
      store: new FileStateStore(storePath),
      hmacSecret: 'test-hmac-secret-0123456789abcdef',
      nowFn: () => now + 30_000,
      maxFailedAttempts: 3,
      lockoutSeconds: 120,
      tokenTtlSeconds: 600,
    });
    const afterRestartLocked = await gw2.handle({
      method: 'POST',
      path: '/admin/login',
      clientIp: '127.0.0.1',
      body: { pin: '083142', deviceId: 'installB_restarted' },
    });
    assert.equal(afterRestartLocked.status, 429);
    assert.ok(afterRestartLocked.body.retryAfterSeconds > 60);

    // Advance past cooldown, rotate PIN on Install A
    now += 125_000;
    const changeRes = await gw2.handle({
      method: 'POST',
      path: '/admin/change-pin',
      headers: { 'x-luna-admin-token': tokenA },
      body: { currentPin: '083142', newPin: '009911' },
    });
    assert.equal(changeRes.status, 200);
    assert.equal(changeRes.body.passwordVersion, 2);

    // Install B old session token is revoked
    const staleWrite = await gw2.handle({
      method: 'POST',
      path: '/admin/versions',
      headers: { 'x-luna-admin-token': tokenB },
      body: { version: 'v1.2.25', url: 'https://example.com/app.apk' },
    });
    assert.equal(staleWrite.status, 401);

    // Old PIN rejected; new leading-zero PIN works across both devices
    const oldPinTry = await gw2.handle({
      method: 'POST',
      path: '/admin/login',
      body: { pin: '083142', deviceId: 'installB' },
    });
    assert.equal(oldPinTry.status, 401);

    const newPinTry = await gw2.handle({
      method: 'POST',
      path: '/admin/login',
      body: { pin: '009911', deviceId: 'installB' },
    });
    assert.equal(newPinTry.status, 200);
  } finally {
    fs.rmSync(tmpDir, { recursive: true, force: true });
  }
});

test('Existing v1.2.24 beta shared password migrates atomically to 6-digit PIN, revokes prior tokens, and never reopens setup', async () => {
  const { saltHex, hashHex } = hashSecretScrypt('LegacyBetaPassword#2026');
  const { gw } = makeTestGateway({
    initialState: {
      admin: {
        passwordHash: hashHex,
        passwordSalt: saltHex,
        passwordVersion: 1,
        updatedAt: '2026-12-10T08:00:00.000Z',
      },
      versions: {
        v_1224_beta: { version: 'v1.2.24 (Beta)', url: 'https://example.com/beta.apk' },
      },
    },
  });

  // Status reports existing beta password requires PIN migration, NEVER unconfigured
  const st = await gw.handle({ method: 'GET', path: '/admin/status' });
  assert.equal(st.status, 200);
  assert.equal(st.body.configured, true);
  assert.equal(st.body.authMode, 'password');
  assert.equal(st.body.requiresPinMigration, true);
  assert.equal(st.body.passwordVersion, 1);

  // First-time setup cannot reopen
  const setupBlocked = await gw.handle({
    method: 'POST',
    path: '/admin/setup-pin',
    body: { pin: '123456' },
  });
  assert.equal(setupBlocked.status, 409);

  // Old client logging in with existing password still works prior to migration
  const oldSession = await gw.handle({
    method: 'POST',
    path: '/admin/login',
    body: { password: 'LegacyBetaPassword#2026', deviceId: 'oldBetaPhone' },
  });
  assert.equal(oldSession.status, 200);
  assert.equal(oldSession.body.requiresPinMigration, true);

  // Wrong password rejected during migration
  const wrongMig = await gw.handle({
    method: 'POST',
    path: '/admin/migrate-to-pin',
    body: { currentPassword: 'WrongPassword!', newPin: '052819' },
  });
  assert.equal(wrongMig.status, 401);

  // Concurrent migrations: strictly ONE wins (200), second gets 409
  const [migA, migB] = await Promise.all([
    gw.handle({
      method: 'POST',
      path: '/admin/migrate-to-pin',
      body: { currentPassword: 'LegacyBetaPassword#2026', newPin: '052819' },
    }),
    gw.handle({
      method: 'POST',
      path: '/admin/migrate-to-pin',
      body: { currentPassword: 'LegacyBetaPassword#2026', newPin: '654321' },
    }),
  ]);
  assert.deepEqual([migA.status, migB.status].sort((a, b) => a - b), [200, 409]);
  const winningPin = migA.status === 200 ? '052819' : '654321';

  // Prior password session token is immediately revoked (passwordVersion bumped 1 -> 2)
  const revokedWrite = await gw.handle({
    method: 'POST',
    path: '/admin/versions',
    headers: { 'x-luna-admin-token': oldSession.body.adminToken },
    body: { version: 'v1.2.25', url: 'https://example.com/a.apk' },
  });
  assert.equal(revokedWrite.status, 401);

  // Public versions remain accessible to ordinary users
  const pub = await gw.handle({ method: 'GET', path: '/versions' });
  assert.equal(pub.status, 200);
  assert.equal(pub.body.versions.length, 1);

  // Status now reports PIN mode, legacy password login no longer works, PIN login works
  const stAfter = await gw.handle({ method: 'GET', path: '/admin/status' });
  assert.equal(stAfter.body.authMode, 'pin');
  assert.equal(stAfter.body.requiresPinMigration, false);
  assert.equal(stAfter.body.passwordVersion, 2);

  const legacyTry = await gw.handle({
    method: 'POST',
    path: '/admin/login',
    body: { password: 'LegacyBetaPassword#2026' },
  });
  assert.equal(legacyTry.status, 400);

  const pinLogin = await gw.handle({
    method: 'POST',
    path: '/admin/login',
    body: { pin: winningPin },
  });
  assert.equal(pinLogin.status, 200);
  assert.equal(pinLogin.body.passwordVersion, 2);
});

test('AI config distinguishes Configured/NotConfigured/UnableToCheck, masks key, and rejects empty overwrite', async () => {
  const { gw, store } = makeTestGateway();
  await gw.handle({ method: 'POST', path: '/admin/setup-pin', body: { pin: '012345' } });
  const login = await gw.handle({ method: 'POST', path: '/admin/login', body: { pin: '012345' } });
  const headers = { 'x-luna-admin-token': login.body.adminToken };

  // Initially not configured
  const emptyStatus = await gw.handle({ method: 'GET', path: '/admin/config/ai', headers });
  assert.equal(emptyStatus.status, 200);
  assert.equal(emptyStatus.body.hasApiKey, false);
  assert.equal(emptyStatus.body.maskedKey, '');

  // Reject whitespace/short keys without setting
  const badPut = await gw.handle({
    method: 'PUT',
    path: '/admin/config/ai',
    headers,
    body: { deepseekApiKey: '' },
  });
  assert.equal(badPut.status, 400);

  // Save valid key -> returns maskedKey only
  const goodPut = await gw.handle({
    method: 'PUT',
    path: '/admin/config/ai',
    headers,
    body: { deepseekApiKey: 'sk-synthetic-1234567890abcd' },
  });
  assert.equal(goodPut.status, 200);
  assert.equal(goodPut.body.hasApiKey, true);
  assert.equal(goodPut.body.maskedKey, 'sk-••••abcd');
  assert.equal(JSON.stringify(goodPut.body).includes('1234567890'), false);

  // Empty overwrite rejected and preserves valid key
  const emptyOverwrite = await gw.handle({
    method: 'PUT',
    path: '/admin/config/ai',
    headers,
    body: { deepseekApiKey: '   ' },
  });
  assert.equal(emptyOverwrite.status, 400);

  const configuredStatus = await gw.handle({ method: 'GET', path: '/admin/config/ai', headers });
  assert.equal(configuredStatus.status, 200);
  assert.equal(configuredStatus.body.hasApiKey, true);
  assert.equal(configuredStatus.body.maskedKey, 'sk-••••abcd');

  // Store failures map to 502 so client shows Unable to check / Usage unavailable
  store.getApiKeyMetadata = async () => { throw new Error('rtdb_down'); };
  store.listTelemetry = async () => { throw new Error('rtdb_down'); };
  const errKey = await gw.handle({ method: 'GET', path: '/admin/config/ai', headers });
  assert.equal(errKey.status, 502);
  const errTel = await gw.handle({ method: 'GET', path: '/admin/telemetry', headers });
  assert.equal(errTel.status, 502);
});

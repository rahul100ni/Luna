'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const { AdminGateway, InMemoryStateStore } = require('../src/gateway');
const { createNodeHttpServer } = require('../src/server');

function makeTestGateway(opts = {}) {
  let now = opts.startTimeMs || 1765350000000; // 2025-12-10 UTC
  const gw = new AdminGateway({
    store: new InMemoryStateStore(opts.initialState),
    hmacSecret: 'test-hmac-secret-0123456789abcdef',
    nowFn: () => now,
    maxFailedAttempts: 3,
    lockoutSeconds: 120,
    tokenTtlSeconds: 600,
  });
  return {
    gw,
    advanceSeconds: (s) => { now += s * 1000; },
  };
}

test('One-time shared password setup is atomic under simultaneous requests and blocks unauthenticated writes', async () => {
  const { gw } = makeTestGateway();

  const st = await gw.handle({ method: 'GET', path: '/admin/status' });
  assert.equal(st.status, 200);
  assert.equal(st.body.configured, false);
  assert.equal(st.body.passwordVersion, 0);

  // Unauthenticated / unconfigured privileged write denied
  const noAuth = await gw.handle({
    method: 'POST',
    path: '/admin/versions',
    body: { version: '9.9.9', url: 'https://example.com/a.apk' },
  });
  assert.equal(noAuth.status, 403);

  // Simultaneous setup from two devices: strictly one wins (201), second gets 409 Conflict
  const [resA, resB] = await Promise.all([
    gw.handle({ method: 'POST', path: '/admin/setup', body: { password: 'FirstSharedPassword#2026' } }),
    gw.handle({ method: 'POST', path: '/admin/setup', body: { password: 'RacePassword#2026' } }),
  ]);
  const statuses = [resA.status, resB.status].sort((a, b) => a - b);
  assert.deepEqual(statuses, [201, 409]);

  // Winning password works; losing race password does not
  const loserLogin = await gw.handle({
    method: 'POST',
    path: '/admin/login',
    body: { password: 'RacePassword#2026', deviceId: 'devB' },
  });
  assert.equal(loserLogin.status, 401);
});

test('Shared password works across two independent devices, rate limits failures, and password change invalidates all sessions', async () => {
  const { gw, advanceSeconds } = makeTestGateway({
    initialState: {
      telemetryEvents: { ev1: { app: 'luna', event: 'app_open', version: '1.2.24', tokens: 200, timestamp: 1 } },
    },
  });

  // 1. Setup on Phone A (no owner UID or Google sign-in)
  const setupRes = await gw.handle({
    method: 'POST',
    path: '/admin/setup',
    body: { password: 'SharedAdminPass#1' },
  });
  assert.equal(setupRes.status, 201);
  assert.equal(setupRes.body.passwordVersion, 1);

  const server = createNodeHttpServer(gw);
  await new Promise((r) => server.listen(0, '127.0.0.1', r));
  const baseUrl = `http://127.0.0.1:${server.address().port}`;
  try {
    // Same shared password logs in on both Phone A and Phone B
    const [rA, rB] = await Promise.all([
      fetch(`${baseUrl}/admin/login`, {
        method: 'POST',
        headers: { 'content-type': 'application/json' },
        body: JSON.stringify({ password: 'SharedAdminPass#1', deviceId: 'phoneA' }),
      }),
      fetch(`${baseUrl}/admin/login`, {
        method: 'POST',
        headers: { 'content-type': 'application/json' },
        body: JSON.stringify({ password: 'SharedAdminPass#1', deviceId: 'phoneB' }),
      }),
    ]);
    assert.equal(rA.status, 200);
    assert.equal(rB.status, 200);
    const bodyA = await rA.json();
    const bodyB = await rB.json();

    // Wrong password lockouts with 429
    for (let i = 0; i < 3; i++) {
      await fetch(`${baseUrl}/admin/login`, {
        method: 'POST',
        headers: { 'content-type': 'application/json' },
        body: JSON.stringify({ password: 'WrongPassword', deviceId: 'attacker' }),
      });
    }
    const locked = await fetch(`${baseUrl}/admin/login`, {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify({ password: 'SharedAdminPass#1', deviceId: 'attacker' }),
    });
    assert.equal(locked.status, 429);
    advanceSeconds(121);

    // Phone A publishes v1.2.24; Phone B & public read it
    const pub = await fetch(`${baseUrl}/admin/versions`, {
      method: 'POST',
      headers: {
        'content-type': 'application/json',
        'x-luna-admin-token': bodyA.adminToken,
      },
      body: JSON.stringify({
        id: 'rc_1224',
        version: 'v1.2.24',
        notes: 'Release v1.2.24',
        url: 'https://github.com/vakya/luna/releases/download/v1.2.24/Luna-arm64-v8a.apk',
      }),
    });
    assert.equal(pub.status, 201);

    const publicVers = await fetch(`${baseUrl}/versions`).then((r) => r.json());
    assert.equal(publicVers.versions.length, 1);
    assert.equal(publicVers.versions[0].version, 'v1.2.24');

    // Change password on Phone A requires currentPassword!
    const badChange = await fetch(`${baseUrl}/admin/change-password`, {
      method: 'POST',
      headers: {
        'content-type': 'application/json',
        'x-luna-admin-token': bodyA.adminToken,
      },
      body: JSON.stringify({
        currentPassword: 'WrongCurrentPassword',
        newPassword: 'UpdatedSharedPass#2',
      }),
    });
    assert.equal(badChange.status, 401);

    const goodChange = await fetch(`${baseUrl}/admin/change-password`, {
      method: 'POST',
      headers: {
        'content-type': 'application/json',
        'x-luna-admin-token': bodyA.adminToken,
      },
      body: JSON.stringify({
        currentPassword: 'SharedAdminPass#1',
        newPassword: 'UpdatedSharedPass#2',
      }),
    });
    assert.equal(goodChange.status, 200);
    const changedBody = await goodChange.json();
    assert.equal(changedBody.passwordVersion, 2);

    // Phone B's previous session token is immediately invalidated (401)
    const staleWrite = await fetch(`${baseUrl}/admin/versions/rc_1224`, {
      method: 'DELETE',
      headers: { 'x-luna-admin-token': bodyB.adminToken },
    });
    assert.equal(staleWrite.status, 401);

    // Old password rejected; new password works across devices
    const oldLogin = await fetch(`${baseUrl}/admin/login`, {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify({ password: 'SharedAdminPass#1', deviceId: 'phoneB' }),
    });
    assert.equal(oldLogin.status, 401);

    const newLoginB = await fetch(`${baseUrl}/admin/login`, {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify({ password: 'UpdatedSharedPass#2', deviceId: 'phoneB' }),
    });
    assert.equal(newLoginB.status, 200);
  } finally {
    await new Promise((r) => server.close(r));
  }
});

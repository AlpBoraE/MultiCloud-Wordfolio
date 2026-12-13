import assert from "node:assert/strict";
import { randomUUID } from "node:crypto";
import test from "node:test";
import { createLocalJWKSet, exportJWK, generateKeyPair, SignJWT } from "jose";
import { createAuthenticator } from "../auth.mjs";

const tenant = randomUUID();
const audience = randomUUID();
const owner = randomUUID();
const now = Math.floor(Date.now() / 1000);
const claims = {
  iss: `https://login.microsoftonline.com/${tenant}/v2.0`, aud: audience,
  tid: tenant, oid: owner, scp: "Other Documents.Access", exp: now + 300,
};
const { privateKey, publicKey } = await generateKeyPair("RS256");
const jwks = createLocalJWKSet({ keys: [{ ...await exportJWK(publicKey), kid: "local" }] });
const authenticate = createAuthenticator(tenant, audience, jwks);

async function bearer(changes, key = privateKey) {
  const token = await new SignJWT({ ...claims, ...changes })
    .setProtectedHeader({ alg: "RS256", kid: "local" }).sign(key);
  return `Bearer ${token}`;
}

test("RS256 verification returns the delegated user's object ID", async () => {
  assert.equal(await authenticate(await bearer({})), owner);
});

test("reject missing, malformed or incorrectly signed tokens", async () => {
  await assert.rejects(authenticate(null));
  await assert.rejects(authenticate("Bearer malformed"));
  const other = await generateKeyPair("RS256");
  await assert.rejects(authenticate(await bearer({}, other.privateKey)));
});

test("reject signed tokens with the wrong issuer, audience, tenant, lifetime, scope or user ID", async () => {
  for (const changes of [
    { iss: "https://example.invalid/v2.0" }, { aud: randomUUID() }, { tid: randomUUID() },
    { exp: now - 10 }, { exp: undefined }, { nbf: now + 300 },
    { scp: undefined }, { scp: "Other Documents.Access.More" }, { scp: ["Documents.Access"] },
    { oid: undefined }, { oid: "../someone" }, { oid: [owner] },
  ]) {
    await assert.rejects(authenticate(await bearer(changes)));
  }
});

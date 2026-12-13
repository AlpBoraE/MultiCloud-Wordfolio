import { createRemoteJWKSet, jwtVerify } from "jose";

const uuid = /^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$/i;
export const isId = value => typeof value === "string" && uuid.test(value);

export function createAuthenticator(tenantId, audience, keys) {
  if (!isId(tenantId) || !isId(audience)) throw new Error("Invalid Entra configuration");
  const authority = `https://login.microsoftonline.com/${tenantId}`;
  const jwks = keys ?? createRemoteJWKSet(new URL(`${authority}/discovery/v2.0/keys`));

  return async function authenticate(authorization) {
    const token = /^Bearer (\S+)$/i.exec(authorization)?.[1];
    if (!token) throw new Error("Missing bearer token");
    const { payload } = await jwtVerify(token, jwks, {
      issuer: `${authority}/v2.0`,
      audience,
      algorithms: ["RS256"],
      requiredClaims: ["exp", "oid", "scp"],
    });
    if (!isId(payload.oid) || typeof payload.scp !== "string" ||
        !payload.scp.split(" ").includes("Documents.Access") ||
        (payload.tid !== undefined && payload.tid !== tenantId)) {
      throw new Error("Invalid document access claims");
    }
    return payload.oid.toLowerCase();
  };
}

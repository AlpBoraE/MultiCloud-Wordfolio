import { isUtf8 } from "node:buffer";
import { randomUUID } from "node:crypto";

const uuid = /^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$/i;
const maxBytes = 1024 * 1024;

function json(statusCode, data) {
  return {
    statusCode,
    headers: { "content-type": "application/json", "cache-control": "no-store" },
    body: JSON.stringify(data),
  };
}

export async function handleRequest(event, storage) {
  // Only the API Gateway JWT authorizer supplies the authenticated user's ID.
  const userId = event.requestContext?.authorizer?.jwt?.claims?.oid;
  if (typeof userId !== "string" || !uuid.test(userId)) {
    return json(401, { error: "Sign in to access documents." });
  }

  try {
    if (event.routeKey === "GET /documents") {
      return json(200, { documents: await storage.list(userId) });
    }
    if (event.routeKey !== "POST /documents") {
      return json(404, { error: "Unknown route." });
    }

    const filename = event.queryStringParameters?.filename;
    if (!filename || Buffer.byteLength(filename) > 255 || !/^[^/\\\x00-\x1f\x7f]+\.txt$/i.test(filename)) {
      return json(400, { error: "Choose a .txt file with a valid filename." });
    }
    const bytes = Buffer.from(event.body ?? "", event.isBase64Encoded ? "base64" : "utf8");
    if (bytes.length > maxBytes) return json(413, { error: "Maximum file size is 1 MiB." });
    if (!bytes.length || !isUtf8(bytes) || bytes.includes(0)) {
      return json(400, { error: "Choose a nonempty UTF-8 text file." });
    }

    const documentId = randomUUID();
    await storage.upload(`${userId}/${documentId}`, filename, bytes);
    return json(202, { documentId });
  } catch {
    // Service errors may contain signed URLs. Never log or return them.
    return json(502, { error: "Document storage is unavailable. Try again." });
  }
}

export async function processUploads(event, bucketName, storage) {
  for (const record of event.Records) {
    const key = decodeURIComponent(record.s3.object.key.replaceAll("+", " "));
    const parts = key.split("/");
    if (record.s3.bucket.name !== bucketName || parts.length !== 2 || !parts.every(id => uuid.test(id))) {
      throw new Error("Unexpected upload source or object key");
    }
    const [userId, documentId] = parts;
    const { fileName, text } = await storage.read(key);
    const wordCount = text.match(/\S+/gu)?.length ?? 0;
    await storage.save(userId, { documentId, fileName, wordCount, uploadedAt: record.eventTime });
  }
}

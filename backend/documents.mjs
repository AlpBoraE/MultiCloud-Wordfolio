import { isUtf8 } from "node:buffer";
import { createHmac, randomUUID, timingSafeEqual } from "node:crypto";
import { text } from "node:stream/consumers";
import { odata } from "@azure/data-tables";
import { isId } from "./auth.mjs";

const maxBytes = 1024 * 1024;
const hexDigest = /^[a-f0-9]{64}$/i;

function sign(blobName, key) {
  // An unavailable Key Vault reference can appear as the literal reference string.
  if (typeof key !== "string" || !hexDigest.test(key)) {
    throw new Error("Queue signing key unavailable");
  }
  return createHmac("sha256", Buffer.from(key, "hex")).update(blobName).digest();
}

function json(status, jsonBody) {
  return { status, jsonBody, headers: { "cache-control": "no-store" } };
}

async function listDocuments(table, owner) {
  const rows = table.listEntities({ queryOptions: { filter: odata`PartitionKey eq ${owner}` } });
  const documents = [];
  for await (const row of rows) {
    if (row.partitionKey !== owner) continue;
    documents.push({
      documentId: row.rowKey, fileName: row.FileName,
      wordCount: row.WordCount, uploadedAt: row.UploadedAt,
    });
  }
  return documents.sort((a, b) => b.uploadedAt.localeCompare(a.uploadedAt));
}

export async function handleRequest(request, authenticate, storage, key) {
  let owner;
  try {
    owner = await authenticate(request.headers.get("authorization"));
  } catch {
    return json(401, { error: "Sign in to access documents." });
  }

  try {
    if (request.method === "GET") {
      return json(200, { documents: await listDocuments(storage.table, owner) });
    }
    if (request.method !== "POST") return json(405, { error: "Unsupported method." });

    const filename = request.query.get("filename");
    if (!filename || Buffer.byteLength(filename) > 255 || !/^[^/\\\x00-\x1f\x7f]+\.txt$/i.test(filename)) {
      return json(400, { error: "Choose a .txt file with a valid filename." });
    }
    const bytes = Buffer.from(await request.arrayBuffer());
    if (bytes.length > maxBytes) return json(413, { error: "Maximum file size is 1 MiB." });
    if (!bytes.length || !isUtf8(bytes) || bytes.includes(0)) {
      return json(400, { error: "Choose a nonempty UTF-8 text file." });
    }

    const documentId = randomUUID();
    const blobName = `${owner}/${documentId}`;
    const signature = sign(blobName, key).toString("hex");
    const blob = storage.uploads.getBlockBlobClient(blobName);
    await blob.uploadData(bytes, {
      conditions: { ifNoneMatch: "*" },
      blobHTTPHeaders: { blobContentType: "text/plain; charset=utf-8" },
      metadata: { filename: encodeURIComponent(filename) },
    });
    // The Functions queue extension decodes the base64 envelope before dispatch.
    const message = Buffer.from(JSON.stringify({ blobName, signature })).toString("base64");
    await storage.queue.sendMessage(message);
    return json(202, { documentId });
  } catch {
    return json(502, { error: "Document storage is unavailable. Try again." });
  }
}

export async function processUpload(message, storage, key) {
  const item = typeof message === "string" ? JSON.parse(message) : message;
  const { blobName, signature } = item ?? {};
  const ids = typeof blobName === "string" ? blobName.split("/") : [];
  if (ids.length !== 2 || !ids.every(isId) ||
      typeof signature !== "string" || !hexDigest.test(signature) ||
      !timingSafeEqual(sign(blobName, key), Buffer.from(signature, "hex"))) {
    throw new Error("Invalid queue message");
  }
  const [partitionKey, rowKey] = ids;
  const blob = await storage.uploads.getBlockBlobClient(blobName).download();
  const contents = await text(blob.readableStreamBody);
  // Queue deliveries can repeat. Use the immutable blob's timestamp and identifiers.
  await storage.table.upsertEntity({
    partitionKey, rowKey,
    FileName: decodeURIComponent(blob.metadata.filename),
    WordCount: contents.match(/\S+/gu)?.length ?? 0,
    UploadedAt: blob.lastModified.toISOString(),
  }, "Replace");
}

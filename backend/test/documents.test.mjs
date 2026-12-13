import assert from "node:assert/strict";
import { randomBytes, randomUUID } from "node:crypto";
import { Readable } from "node:stream";
import test from "node:test";
import functions from "@azure/functions";
import { handleRequest, processUpload } from "../documents.mjs";
import { createStorage } from "../storage.mjs";

const key = randomBytes(32).toString("hex");
const owner = randomUUID();
const other = randomUUID();
const date = new Date("2026-01-10T10:00:00Z");
const filename = "Türkçe + notes.TXT";

function upload(name = filename, body = " one\tiki\n  üç! ") {
  return new functions.HttpRequest({
    method: "POST", body: { bytes: Buffer.from(body) },
    url: `https://example.invalid/api/documents?filename=${encodeURIComponent(name)}&userId=${other}`,
  });
}

function memoryStorage() {
  const blobs = new Map();
  const rows = new Map();
  const messages = [];
  return {
    blobs, rows, messages,
    uploads: {
      getBlockBlobClient(name) {
        return {
          uploadData(bytes, options) { blobs.set(name, { bytes, metadata: options.metadata }); },
          download() {
            const { bytes, metadata } = blobs.get(name);
            return { readableStreamBody: Readable.from([bytes]), metadata, lastModified: date };
          },
        };
      },
    },
    queue: { sendMessage: message => messages.push(Buffer.from(message, "base64").toString()) },
    table: {
      upsertEntity(row, mode) {
        assert.equal(mode, "Replace");
        rows.set(row.rowKey, row);
      },
      listEntities({ queryOptions }) {
        assert.equal(queryOptions.filter, `PartitionKey eq '${owner}'`);
        return rows.values();
      },
    },
  };
}

test("upload, queue delivery, retry and account-scoped history round trip", async () => {
  const storage = memoryStorage();
  const result = await handleRequest(upload(), () => owner, storage, key);
  assert.equal(result.status, 202);
  const { documentId } = result.jsonBody;
  const blob = storage.blobs.get(`${owner}/${documentId}`);
  assert.equal(decodeURIComponent(blob.metadata.filename), filename);
  assert.equal(storage.rows.size, 0);
  const [message] = storage.messages;
  await processUpload(JSON.parse(message), storage, key);
  await processUpload(message, storage, key);
  assert.equal(storage.rows.size, 1);
  assert.deepEqual(storage.rows.get(documentId), {
    partitionKey: owner, rowKey: documentId, FileName: filename, WordCount: 3,
    UploadedAt: date.toISOString(),
  });
  storage.rows.set("private", { partitionKey: other, rowKey: "private" });
  const history = await handleRequest({ method: "GET", headers: new Headers() }, () => owner, storage, key);
  assert.equal(history.status, 200);
  assert.deepEqual(history.jsonBody.documents, [{
    documentId, fileName: filename, wordCount: 3, uploadedAt: date.toISOString(),
  }]);
});

test("tampered queue notifications fail before accessing the blob", async () => {
  const storage = memoryStorage();
  await handleRequest(upload(), () => owner, storage, key);
  const message = JSON.parse(storage.messages[0]);
  for (const change of [
    { blobName: message.blobName.replace(owner, other) }, { blobName: "../bad" },
    { signature: "bad" }, { signature: undefined }, { signature: randomBytes(32).toString("hex") },
  ]) {
    await assert.rejects(processUpload({ ...message, ...change }, {}, key), /Invalid queue message/);
  }
  await assert.rejects(processUpload(message, {}, randomBytes(32).toString("hex")), /Invalid queue message/);
});

test("missing or unresolved signing key fails before publishing or processing", async () => {
  const storage = memoryStorage();
  await handleRequest(upload(), () => owner, storage, key);
  for (const invalid of [undefined, "", "@Microsoft.KeyVault(SecretUri=unavailable)", "abcd"]) {
    const result = await handleRequest(upload(), () => owner, storage, invalid);
    assert.equal(result.status, 502);
    await assert.rejects(processUpload(storage.messages[0], storage, invalid), /key unavailable/);
  }
  assert.equal(storage.blobs.size, 1);
  assert.equal(storage.messages.length, 1);
  assert.equal(storage.rows.size, 0);
});

test("authentication failures, unsafe names and invalid files never reach storage", async () => {
  const result = await handleRequest(upload(), () => { throw new Error("private"); }, {}, key);
  assert.equal(result.status, 401);
  assert.doesNotMatch(JSON.stringify(result), /private/);
  for (const invalid of [
    upload("a.pdf"), upload("../x.txt"), upload("a\\b.txt"), upload("ç".repeat(126) + ".txt"),
    upload(filename, ""), upload(filename, [255]), upload(filename, [0]),
  ]) {
    assert.equal((await handleRequest(invalid, () => owner, {}, key)).status, 400);
  }
  const large = upload(filename, Buffer.alloc(1024 * 1024 + 1, "x"));
  assert.equal((await handleRequest(large, () => owner, {}, key)).status, 413);
});

test("a queue outage cannot produce a successful upload response or reveal service errors", async () => {
  const storage = memoryStorage();
  storage.queue.sendMessage = () => { throw new Error("private details"); };
  const response = await handleRequest(upload(), () => owner, storage, key);
  assert.equal(response.status, 502);
  assert.doesNotMatch(JSON.stringify(response), /private details/);
});

test("Functions registers both triggers and managed identity clients use the expected resources", async t => {
  const http = t.mock.method(functions.app, "http", () => {});
  const queue = t.mock.method(functions.app, "storageQueue", () => {});
  await import("../index.mjs");
  const api = http.mock.calls[0].arguments[1];
  assert.equal(api.route, "documents");
  assert.equal(api.authLevel, "anonymous");
  assert.deepEqual(api.methods, ["GET", "POST"]);
  const trigger = queue.mock.calls[0].arguments[1];
  assert.equal(trigger.queueName, "word-counts");
  assert.equal(trigger.connection, "AzureWebJobsStorage");
  const storage = createStorage({
    AZURE_CLIENT_ID: randomUUID(), STORAGE_ACCOUNT_NAME: "example", TABLE_ENDPOINT: "https://example.table.core.windows.net/",
  });
  assert.equal(storage.uploads.url, "https://example.blob.core.windows.net/uploads");
  assert.equal(storage.queue.url, "https://example.queue.core.windows.net/word-counts");
  assert.equal(storage.table.tableName, "Documents");
});

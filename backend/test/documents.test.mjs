import assert from "node:assert/strict";
import test from "node:test";
import { handleRequest, processUploads } from "../documents.mjs";

const owner = "a2fa7faa-b96f-45d6-b6cc-872f627a5c9a";
const other = "499ac739-27f7-4c36-90cf-1d778386270d";
const requestContext = { authorizer: { jwt: { claims: { oid: owner } } } };
const upload = {
  routeKey: "POST /documents",
  requestContext,
  queryStringParameters: { filename: "eteğim + notes.TXT" },
  isBase64Encoded: true,
  body: Buffer.from(" Türkçe\tİngilizce\n  three! ").toString("base64"),
};

function notification(key) {
  return {
    eventTime: "2026-12-10T12:00:00.000Z",
    s3: { bucket: { name: "docs" }, object: { key: encodeURIComponent(key) } },
  };
}

test("upload, process the S3 notification and return only the owner's documents", async () => {
  const files = new Map();
  const rows = new Map();
  const storage = {
    upload: (key, fileName, bytes) => files.set(key, { fileName, text: bytes.toString() }),
    read: key => files.get(key),
    save: (userId, doc) => rows.set(userId, [doc]),
    list: userId => rows.get(userId) ?? [],
  };

  const response = await handleRequest(upload, storage);
  assert.equal(response.statusCode, 202);
  const { documentId } = JSON.parse(response.body);
  const key = `${owner}/${documentId}`;
  assert.ok(files.has(key));
  assert.equal(rows.size, 0);

  const record = notification(key);
  await processUploads({ Records: [record] }, "docs", storage);
  const history = await handleRequest({
    routeKey: "GET /documents", requestContext, queryStringParameters: { userId: other },
  }, storage);
  assert.equal(history.statusCode, 200);
  assert.deepEqual(JSON.parse(history.body), {
    documents: [{
      documentId, fileName: upload.queryStringParameters.filename,
      wordCount: 3, uploadedAt: record.eventTime,
    }],
  });
});

test("missing or malformed authorizer claims cannot read or write documents", async () => {
  for (const routeKey of ["GET /documents", "POST /documents"]) {
    for (const oid of [undefined, "' or PartitionKey ne '", [owner]]) {
      const requestContext = { authorizer: { jwt: { claims: { oid } } } };
      const result = await handleRequest({ ...upload, routeKey, requestContext }, {});
      assert.equal(result.statusCode, 401);
    }
  }
});

test("reject unsafe names, invalid text, empty files and oversized documents", async () => {
  for (const filename of ["../x.txt", "..\\x.txt", "x.pdf", "", "a\nb.txt", "ç".repeat(126) + ".txt"]) {
    const result = await handleRequest({ ...upload, queryStringParameters: { filename } }, {});
    assert.equal(result.statusCode, 400);
  }
  for (const bytes of [Buffer.alloc(0), Buffer.from([0xff]), Buffer.from([0])]) {
    const result = await handleRequest({ ...upload, body: bytes.toString("base64") }, {});
    assert.equal(result.statusCode, 400);
  }
  const body = Buffer.alloc(1024 * 1024 + 1, "a").toString("base64");
  assert.equal((await handleRequest({ ...upload, body }, {})).statusCode, 413);
});

test("worker processes all records, counts whitespace as zero and rejects unexpected keys", async () => {
  const results = [];
  const storage = {
    read: () => ({ fileName: "spaces.txt", text: "\t\n  " }),
    save: (userId, doc) => results.push(doc.wordCount),
  };
  const record = notification(`${owner}/${other}`);
  await processUploads({ Records: [record, record] }, "docs", storage);
  assert.deepEqual(results, [0, 0]);
  await assert.rejects(processUploads({ Records: [record] }, "wrong", storage), /Unexpected/);
  await assert.rejects(processUploads({ Records: [notification("bad/key")] }, "docs", storage), /Unexpected/);
});

test("API never reflects storage errors", async () => {
  const result = await handleRequest(upload, { upload() { throw new Error("private details"); } });
  assert.equal(result.statusCode, 502);
  assert.doesNotMatch(result.body, /private details/);
});

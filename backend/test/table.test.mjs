import assert from "node:assert/strict";
import test from "node:test";
import { createTableClient } from "../table.mjs";

const url = "https://example.table.core.windows.net/Documents";
const table = createTableClient(url, "?sig=fake%2Btest");

test("S3 retries replace the same Azure row", async t => {
  const calls = [];
  t.mock.method(globalThis, "fetch", async (target, init) => {
    calls.push({ target, method: init.method, body: JSON.parse(init.body) });
    return new Response(null, { status: 204 });
  });
  const doc = { documentId: "id", fileName: "x.txt", wordCount: 0, uploadedAt: "2026-01-01" };
  await table.save("owner", doc);
  await table.save("owner", doc);
  assert.deepEqual(calls[0], {
    target: `${url}(PartitionKey='owner',RowKey='id')?sig=fake%2Btest`, method: "PUT",
    body: { PartitionKey: "owner", RowKey: "id", FileName: "x.txt", WordCount: 0, UploadedAt: "2026-01-01" },
  });
  assert.deepEqual(calls[0], calls[1]);
});

test("every results page is partition-filtered and history is sorted newest first", async t => {
  const requests = [];
  t.mock.method(globalThis, "fetch", async target => {
    requests.push(new URL(target).searchParams);
    const first = requests.length === 1;
    const row = { RowKey: first ? "a" : "b", UploadedAt: first ? "2026-01-01" : "2026-02-01" };
    const headers = first ? { "x-ms-continuation-NextPartitionKey": "next+", "x-ms-continuation-NextRowKey": "1" } : {};
    return Response.json({ value: [row] }, { headers });
  });
  const docs = await table.list("owner");
  assert.deepEqual(docs.map(doc => doc.documentId), ["b", "a"]);
  for (const query of requests) {
    assert.equal(query.get("$filter"), "PartitionKey eq 'owner'");
    assert.equal(query.get("sig"), "fake+test");
  }
  assert.equal(requests[1].get("NextPartitionKey"), "next+");
  assert.equal(requests[1].get("NextRowKey"), "1");
});

test("network and Azure errors reach the worker without signed URLs", async t => {
  const mock = t.mock.method(globalThis, "fetch", async target => { throw new Error(target); });
  await assert.rejects(table.list("owner"), { message: "Azure Table request failed" });
  mock.mock.mockImplementation(async target => new Response(target, { status: 403 }));
  await assert.rejects(table.list("owner"), { message: "Azure Table returned HTTP 403" });
});

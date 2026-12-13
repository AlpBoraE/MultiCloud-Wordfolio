import test from "node:test";
import assert from "node:assert/strict";
import { requestDocuments, validateFile } from "./documents.js";

test("accepts .txt files through the exact 1 MiB limit", () => {
  assert.equal(validateFile({ name: "notebook.TXT", size: 1024 * 1024 }), "");
  assert.equal(validateFile({ name: "ödev.txt", size: 1 }), "");
});

test("rejects missing, empty, oversized and non-text uploads and overlong UTF-8 names", () => {
  for (const file of [
    undefined,
    { name: "empty.txt", size: 0 },
    { name: "large.txt", size: 1024 * 1024 + 1 },
    { name: "text.txt.exe", size: 16 },
    { name: "ö".repeat(126) + ".txt", size: 16 }
  ]) {
    assert.ok(validateFile(file));
  }
});

test("forwards the raw file with its encoded name and bearer token", async (t) => {
  const file = new File(["hello"], "one + two & üç.txt");
  const send = t.mock.method(globalThis, "fetch", async () => Response.json({ documentId: "123" }, { status: 202 }));
  const result = await requestDocuments("https://api.example.com", "token", file);
  const [url, options] = send.mock.calls[0].arguments;
  assert.equal(url.pathname, "/documents");
  assert.equal(url.searchParams.get("filename"), file.name);
  assert.equal(options.method, "POST");
  assert.equal(options.headers.Authorization, "Bearer token");
  assert.equal(options.headers["Content-Type"], "application/octet-stream");
  assert.equal(options.body, file);
  assert.equal(result.documentId, "123");
});

test("loads history using the authenticated GET endpoint", async (t) => {
  const send = t.mock.method(globalThis, "fetch", async () => Response.json({ documents: [] }));
  const result = await requestDocuments("https://api.example.com", "token");
  const [url, options] = send.mock.calls[0].arguments;
  assert.equal(url.href, "https://api.example.com/documents");
  assert.equal(options.method, "GET");
  assert.equal(options.headers.Authorization, "Bearer token");
  assert.deepEqual(result.documents, []);
});

test("preserves the /api prefix for history and uploads with or without a trailing slash", async (t) => {
  const send = t.mock.method(globalThis, "fetch", async () => Response.json({}));
  const file = new File(["hello"], "demo.txt");
  for (const base of ["https://example.com/api", "https://example.com/api/"]) {
    await requestDocuments(base, "token");
    assert.equal(send.mock.calls.at(-1).arguments[0].href, "https://example.com/api/documents");

    await requestDocuments(base, "token", file);
    assert.equal(send.mock.calls.at(-1).arguments[0].href, "https://example.com/api/documents?filename=demo.txt");
  }
});

test("a rejected upload does not report success", async (t) => {
  t.mock.method(globalThis, "fetch", async () => new Response(null, { status: 400 }));
  await assert.rejects(requestDocuments("https://api.example.com", "token", new File(["a"], "a.txt")), /UTF-8/);
});

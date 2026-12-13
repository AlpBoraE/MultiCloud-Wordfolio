// Both IDs are validated UUIDs. The SAS grants access to this table alone.
export function createTableClient(url, sas) {
  const token = sas.trim().replace(/^\?/, "");

  async function request(path, entity) {
    const separator = path.includes("?") ? "&" : "?";
    const response = await fetch(`${url}${path}${separator}${token}`, {
      method: entity ? "PUT" : "GET",
      headers: {
        "x-ms-version": "2023-11-03",
        "x-ms-date": new Date().toUTCString(),
        "accept": "application/json;odata=nometadata",
        "content-type": "application/json",
      },
      body: entity ? JSON.stringify(entity) : undefined,
      redirect: "error",
      signal: AbortSignal.timeout(8000),
    }).catch(() => {
      // A fetch error may include the signed URL. Keep the worker's logs safe.
      throw new Error("Azure Table request failed");
    });
    if (!response.ok) throw new Error(`Azure Table returned HTTP ${response.status}`);
    return response;
  }

  return {
    async save(userId, { documentId, fileName, wordCount, uploadedAt }) {
      // Insert or replace the same row if S3 delivers a notification again.
      await request(`(PartitionKey='${userId}',RowKey='${documentId}')`, {
        PartitionKey: userId, RowKey: documentId,
        FileName: fileName, WordCount: wordCount, UploadedAt: uploadedAt,
      });
    },

    async list(userId) {
      const documents = [];
      const query = `()?$filter=PartitionKey%20eq%20'${userId}'`;
      let continuation = "";
      do {
        const response = await request(query + continuation);
        const { value } = await response.json();
        for (const row of value) {
          documents.push({
            documentId: row.RowKey, fileName: row.FileName,
            wordCount: row.WordCount, uploadedAt: row.UploadedAt,
          });
        }
        const next = new URLSearchParams();
        for (const key of ["NextPartitionKey", "NextRowKey"]) {
          const cursor = response.headers.get(`x-ms-continuation-${key}`);
          if (cursor) next.set(key, cursor);
        }
        continuation = next.size ? `&${next}` : "";
      } while (continuation);
      return documents.sort((a, b) => b.uploadedAt.localeCompare(a.uploadedAt));
    },
  };
}

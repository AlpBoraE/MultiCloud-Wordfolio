import { PutObjectCommand, S3Client } from "@aws-sdk/client-s3";
import { handleRequest } from "./documents.mjs";
import { openTable } from "./secrets.mjs";

const s3 = new S3Client();

export async function handler(event) {
  return handleRequest(event, {
    async upload(key, filename, bytes) {
      await s3.send(new PutObjectCommand({
        Bucket: process.env.BUCKET_NAME,
        Key: key,
        Body: bytes,
        ContentType: "text/plain; charset=utf-8",
        // S3 exposes user metadata through HTTP headers. Keep it ASCII-safe.
        Metadata: { filename: encodeURIComponent(filename) },
      }));
    },
    async list(userId) {
      const table = await openTable();
      return table.list(userId);
    },
  });
}

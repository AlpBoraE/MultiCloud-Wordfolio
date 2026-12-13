import { GetObjectCommand, S3Client } from "@aws-sdk/client-s3";
import { processUploads } from "./documents.mjs";
import { openTable } from "./secrets.mjs";

const s3 = new S3Client();

export async function handler(event) {
  const table = await openTable();
  await processUploads(event, process.env.BUCKET_NAME, {
    async read(key) {
      const file = await s3.send(new GetObjectCommand({
        Bucket: process.env.BUCKET_NAME,
        Key: key,
      }));
      return {
        fileName: decodeURIComponent(file.Metadata.filename),
        text: await file.Body.transformToString("utf-8"),
      };
    },
    save: table.save,
  });
}

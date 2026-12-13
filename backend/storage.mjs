import { ManagedIdentityCredential } from "@azure/identity";
import { ContainerClient } from "@azure/storage-blob";
import { QueueClient } from "@azure/storage-queue";
import { TableClient } from "@azure/data-tables";
import { isId } from "./auth.mjs";

export const queueName = "word-counts";

export function createStorage(env) {
  const account = env.STORAGE_ACCOUNT_NAME;
  if (!isId(env.AZURE_CLIENT_ID) || !account || !env.TABLE_ENDPOINT) {
    throw new Error("Missing storage settings or managed identity");
  }
  const credential = new ManagedIdentityCredential(env.AZURE_CLIENT_ID);
  return {
    uploads: new ContainerClient(`https://${account}.blob.core.windows.net/uploads`, credential),
    queue: new QueueClient(`https://${account}.queue.core.windows.net/${queueName}`, credential),
    table: new TableClient(env.TABLE_ENDPOINT, "Documents", credential),
  };
}

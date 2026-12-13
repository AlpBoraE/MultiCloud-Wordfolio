import { app } from "@azure/functions";
import { createAuthenticator } from "./auth.mjs";
import { handleRequest, processUpload } from "./documents.mjs";
import { createStorage, queueName } from "./storage.mjs";

// Register both triggers before loading deployment settings or acquiring tokens.
let storage;
let authenticate;

app.http("documents", {
  authLevel: "anonymous",
  methods: ["GET", "POST"],
  route: "documents",
  handler(request) {
    authenticate ??= createAuthenticator(process.env.ENTRA_TENANT_ID, process.env.ENTRA_API_CLIENT_ID);
    storage ??= createStorage(process.env);
    return handleRequest(request, authenticate, storage, process.env.QUEUE_SIGNING_KEY);
  },
});

app.storageQueue("wordCount", {
  queueName,
  connection: "AzureWebJobsStorage",
  handler(message) {
    storage ??= createStorage(process.env);
    return processUpload(message, storage, process.env.QUEUE_SIGNING_KEY);
  },
});

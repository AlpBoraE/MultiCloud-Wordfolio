import { GetSecretValueCommand, SecretsManagerClient } from "@aws-sdk/client-secrets-manager";
import { createTableClient } from "./table.mjs";

const secrets = new SecretsManagerClient();

export async function openTable() {
  const result = await secrets.send(new GetSecretValueCommand({
    SecretId: process.env.TABLE_SECRET_ARN,
  }));
  return createTableClient(process.env.TABLE_URL, result.SecretString);
}

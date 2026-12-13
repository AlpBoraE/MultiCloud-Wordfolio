import { InteractionRequiredAuthError, PublicClientApplication } from "@azure/msal-browser";
import { requestDocuments, validateFile } from "./documents.js";

const byId = (id) => document.getElementById(id);
const signIn = byId("sign-in");
const upload = byId("upload");
const fileInput = byId("file");
const submit = byId("submit");
const refresh = byId("refresh");
const historyStatus = byId("history-status");
const dateFormat = new Intl.DateTimeFormat(undefined, { dateStyle: "medium", timeStyle: "short" });
const countFormat = new Intl.NumberFormat();

function status(id, message, error = false) {
  const element = byId(id);
  element.textContent = message;
  element.classList.toggle("error", error);
}

function gtag() {
  window.dataLayer.push(arguments);
}

function setupAnalytics(id) {
  window.dataLayer = window.dataLayer || [];
  const tag = document.createElement("script");
  tag.async = true;
  tag.src = `https://www.googletagmanager.com/gtag/js?id=${encodeURIComponent(id)}`;
  document.head.append(tag);
  gtag("js", new Date());
  gtag("config", id);
}

function renderHistory(documents) {
  const rows = byId("documents");
  rows.replaceChildren();
  for (const { fileName, wordCount, uploadedAt } of documents) {
    const row = rows.insertRow();
    row.insertCell().textContent = fileName;
    row.insertCell().textContent = countFormat.format(wordCount);
    row.insertCell().textContent = dateFormat.format(new Date(uploadedAt));
  }
  historyStatus.textContent = documents.length ? "" : "Your word counts will appear here.";
}

function openWorkspace(request) {
  byId("welcome").hidden = true;
  byId("privacy").hidden = true;
  byId("account").hidden = false;
  byId("workspace").hidden = false;

  async function loadHistory() {
    refresh.disabled = true;
    historyStatus.textContent = "Loading history…";
    try {
      const { documents } = await request();
      renderHistory(documents);
    } catch {
      historyStatus.textContent = "Couldn’t load history. Try refreshing again.";
    } finally {
      refresh.disabled = false;
    }
  }

  fileInput.addEventListener("change", () => {
    const error = validateFile(fileInput.files[0]);
    submit.disabled = Boolean(error);
    status("upload-status", error, true);
  });
  upload.addEventListener("submit", async (event) => {
    event.preventDefault();
    const file = fileInput.files[0];
    if (validateFile(file)) return;
    fileInput.disabled = submit.disabled = true;
    status("upload-status", "Uploading…");
    try {
      await request(file);
      gtag("event", "document_uploaded");
      upload.reset();
      status("upload-status", "Uploaded. Refresh your history in a few seconds to see the word count.");
    } catch (error) {
      status("upload-status", error.message, true);
      submit.disabled = false;
    } finally {
      fileInput.disabled = false;
    }
  });
  refresh.addEventListener("click", loadHistory);
  loadHistory();
}

async function start() {
  const response = await fetch("./config.json", { cache: "no-store" });
  if (!response.ok) throw new Error("Missing configuration");
  const { clientId, tenantId, apiScope, apiUrl, gaMeasurementId } = await response.json();
  const client = new PublicClientApplication({
    auth: {
      clientId,
      authority: `https://login.microsoftonline.com/${tenantId}`,
      redirectUri: `${location.origin}/redirect.html`,
      postLogoutRedirectUri: `${location.origin}/`
    }
  });
  await client.initialize();
  const scopes = [apiScope];
  const result = await client.handleRedirectPromise().catch(() => {
    status("sign-in-status", "Microsoft sign-in didn’t finish. Try again.", true);
  });
  setupAnalytics(gaMeasurementId);
  const account = result?.account ?? client.getActiveAccount();
  if (!account) {
    signIn.disabled = false;
    signIn.addEventListener("click", async () => {
      signIn.disabled = true;
      try {
        await client.loginRedirect({ scopes });
      } catch {
        signIn.disabled = false;
        status("sign-in-status", "Microsoft sign-in didn’t finish. Try again.", true);
      }
    });
    return;
  }
  client.setActiveAccount(account);
  byId("username").textContent = account.name || account.username;
  byId("sign-out").addEventListener("click", () => client.logoutRedirect({ account }));
  openWorkspace(async (file) => {
    let token;
    try {
      token = await client.acquireTokenSilent({ scopes, account });
    } catch (error) {
      if (error instanceof InteractionRequiredAuthError) {
        await client.acquireTokenRedirect({ scopes, account });
      }
      throw new Error("Your session has expired. Sign in again.");
    }
    return requestDocuments(apiUrl, token.accessToken, file);
  });
}

start().catch(() => status("sign-in-status", "Microsoft sign-in is unavailable. Please try again later.", true));

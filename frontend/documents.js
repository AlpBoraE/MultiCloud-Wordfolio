export function validateFile(file) {
  if (!file || !/\.txt$/i.test(file.name)) return "Select a .txt file.";
  if (new TextEncoder().encode(file.name).length > 255) return "Choose a shorter file name.";
  if (file.size === 0) return "Choose a file that contains text.";
  if (file.size > 1024 * 1024) return "Choose a file no larger than 1 MiB.";
  return "";
}

export async function requestDocuments(apiUrl, accessToken, file) {
  const headers = { Authorization: `Bearer ${accessToken}` };
  const url = new URL("documents", apiUrl.endsWith("/") ? apiUrl : apiUrl + "/");
  if (file) {
    url.searchParams.set("filename", file.name);
    headers["Content-Type"] = "application/octet-stream";
  }
  const response = await fetch(url, {
    method: file ? "POST" : "GET",
    headers,
    body: file
  });
  if (response.status === 400 || response.status === 413) {
    throw new Error("Check that your file is plain UTF-8 text up to 1 MiB.");
  }
  if (!response.ok) throw new Error("The document service is unavailable. Try again later.");
  return response.json();
}

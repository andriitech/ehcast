export function json(body: unknown, status = 200, cacheSeconds = 0): Response {
  return Response.json(body, {
    status,
    headers: {
      "Cache-Control": cacheSeconds
        ? `public, max-age=${cacheSeconds}`
        : "no-store",
      "X-Robots-Tag": "noindex",
    },
  });
}

// A cross-site form can POST text/plain without a preflight, so only same-origin JSON passes.
export function rejectCrossSiteJson(request: Request): Response | null {
  const origin = request.headers.get("Origin");
  if (origin !== new URL(request.url).origin) {
    return json({ error: "Cross-site requests are not accepted." }, 403);
  }
  const type = request.headers.get("Content-Type") ?? "";
  if (type.split(";")[0].trim().toLowerCase() !== "application/json") {
    return json({ error: "Send the request as JSON." }, 415);
  }
  return null;
}

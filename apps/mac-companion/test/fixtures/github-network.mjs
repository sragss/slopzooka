const fetchFromNetwork = globalThis.fetch;
globalThis.fetch = (input, init) => {
  const url = new URL(input instanceof Request ? input.url : input);
  if (url.href === "https://api.github.com/users/test")
    return Promise.resolve(Response.json({ id: 42, login: "Test", type: "Organization" }));
  if (url.origin === "https://api.github.com")
    return Promise.reject(new TypeError("fetch failed"));
  if (url.href === "https://avatars.githubusercontent.com/u/42?s=80")
    return Promise.resolve(
      new Response("avatar fixture", {
        headers: { "Content-Type": "image/png" },
      }),
    );
  return fetchFromNetwork(input, init);
};

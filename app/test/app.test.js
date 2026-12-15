const { test, before, after } = require("node:test");
const assert = require("node:assert/strict");
const { createServer } = require("../src/app");

let server;
let baseUrl;

before(async () => {
  server = createServer({ version: "abc1234" });
  await new Promise((resolve) => server.listen(0, resolve));
  baseUrl = `http://127.0.0.1:${server.address().port}`;
});

after(() => {
  server.close();
});

test("GET /health returns ok", async () => {
  const res = await fetch(`${baseUrl}/health`);
  assert.equal(res.status, 200);
  assert.deepEqual(await res.json(), { status: "ok" });
});

test("GET / returns app name, version and message", async () => {
  const res = await fetch(`${baseUrl}/`);
  assert.equal(res.status, 200);
  assert.match(res.headers.get("content-type"), /application\/json/);
  assert.deepEqual(await res.json(), {
    app: "aws-cicd-pipeline",
    version: "abc1234",
    message: "Hello from ECS Fargate, shipped on merge to main with GitHub Actions and OIDC",
  });
});

test("unknown path returns 404", async () => {
  const res = await fetch(`${baseUrl}/missing`);
  assert.equal(res.status, 404);
});

test("non-GET method returns 404", async () => {
  const res = await fetch(`${baseUrl}/`, { method: "POST" });
  assert.equal(res.status, 404);
});

const http = require("node:http");

const APP_NAME = "aws-cicd-pipeline";
const MESSAGE = "Hello from ECS Fargate, shipped on merge to main with GitHub Actions and OIDC";

// APP_VERSION is the git SHA, set in the task definition by the deploy workflow
function routes(version) {
  return {
    "/health": () => ({ status: "ok" }),
    "/": () => ({ app: APP_NAME, version, message: MESSAGE }),
  };
}

function createServer({ version = process.env.APP_VERSION || "local" } = {}) {
  const handlers = routes(version);

  return http.createServer((req, res) => {
    const path = new URL(req.url, "http://localhost").pathname;
    const handler = req.method === "GET" ? handlers[path] : undefined;
    const status = handler ? 200 : 404;
    const body = handler ? handler() : { error: "not found" };

    res.writeHead(status, { "Content-Type": "application/json" });
    res.end(JSON.stringify(body));
  });
}

module.exports = { createServer, APP_NAME, MESSAGE };

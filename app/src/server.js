const { createServer } = require("./app");

const PORT = Number(process.env.PORT || 3000);
const server = createServer();

server.listen(PORT, () => {
  console.log(`Listening on port ${PORT}`);
});

// ECS sends SIGTERM before it stops a task
process.on("SIGTERM", () => {
  server.close(() => process.exit(0));
});

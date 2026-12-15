# Node.js LTS from the ECR Public mirror of the official image (no Docker Hub rate limits).
# The target platform (linux/amd64) is set with --platform at build time.
FROM public.ecr.aws/docker/library/node:26-alpine

WORKDIR /app

COPY package.json package-lock.json ./
RUN npm ci --omit=dev

COPY src/ ./src/

ENV NODE_ENV=production PORT=3000
EXPOSE 3000

HEALTHCHECK --interval=30s --timeout=3s --start-period=10s --retries=3 \
  CMD wget -q -O /dev/null http://127.0.0.1:3000/health || exit 1

USER node
CMD ["node", "src/server.js"]

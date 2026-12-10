
FROM node:20-alpine

ENV NODE_ENV=production

WORKDIR /app

# Copy the root package required by the local file dependency.
COPY package.json ./

# Copy backend package files.
COPY backend/package.json backend/package-lock.json ./backend/

# Install backend production dependencies from the backend directory.
WORKDIR /app/backend
RUN npm ci --omit=dev && npm cache clean --force

# Copy the backend source code.
COPY backend/ ./

# Run without root privileges.
USER node

EXPOSE 5000

CMD ["node", "server.js"]


# Build the React frontend
FROM node:20-alpine AS build

WORKDIR /app

# Copy the root package required by the local dependency.
COPY package.json ./

# Copy frontend package files and lockfile.
COPY frontend/package.json frontend/package-lock.json ./frontend/

WORKDIR /app/frontend

# Install frontend dependencies.
RUN npm ci

# Copy frontend source.
COPY frontend/ ./

ARG VITE_API_BASE_URL
ENV VITE_API_BASE_URL=$VITE_API_BASE_URL

RUN npm run build

# Serve using an unprivileged NGINX image.
FROM nginxinc/nginx-unprivileged:alpine

COPY frontend/nginx.conf /etc/nginx/conf.d/default.conf
COPY --from=build /app/frontend/dist /usr/share/nginx/html
USER 101
EXPOSE 8080

CMD ["nginx", "-g", "daemon off;"]

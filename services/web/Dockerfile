# Static console + reverse proxy to payments-api. Runs as nginx's unprivileged user (uid 101).
FROM nginxinc/nginx-unprivileged:stable-alpine
COPY nginx.conf /etc/nginx/conf.d/default.conf
COPY public/ /usr/share/nginx/html/
EXPOSE 8080

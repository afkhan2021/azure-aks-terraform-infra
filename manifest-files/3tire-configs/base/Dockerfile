FROM nginx:alpine

COPY index.html /usr/share/nginx/html/index.html
COPY 40-environment.sh /docker-entrypoint.d/40-environment.sh

RUN chmod 755 /docker-entrypoint.d/40-environment.sh

EXPOSE 80

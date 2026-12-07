FROM nginx:alpine
ARG BUILD_SHA=unknown

RUN mkdir -p /usr/share/nginx/html/stream

EXPOSE 80

LABEL com.awroberts.build-sha="${BUILD_SHA}"

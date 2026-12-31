# syntax=docker/dockerfile:1
FROM alpine:3 AS base
ARG NAME=world
RUN echo "Hello, ${NAME}" \
    && echo done
CMD ["sh", "-c", "echo ready"]

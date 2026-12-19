# Multi-stage minimal Dockerfile for AstraCast Relay SFU (astracast-core)
FROM golang:1.24-alpine AS builder
WORKDIR /src
COPY server/go.mod server/go.sum* ./
RUN go mod download
COPY server/ ./
RUN CGO_ENABLED=0 GOOS=linux go build -ldflags="-s -w" -o /out/astracast-core ./cmd/astracast-core

FROM alpine:3.21
RUN apk add --no-cache ca-certificates tzdata
WORKDIR /app
COPY --from=builder /out/astracast-core /app/astracast-core
EXPOSE 7788/tcp
EXPOSE 50000-50100/udp
ENTRYPOINT ["/app/astracast-core"]
CMD ["--mode=relay", "--addr=:7788", "--udp-range=50000-50100", "--no-discovery", "--native-ingest=false"]

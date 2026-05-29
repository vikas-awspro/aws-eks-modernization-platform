# syntax=docker/dockerfile:1.7
# Multi-stage build → distroless final image (~15 MB).
# Image SBOM + provenance attestations are produced by the CI workflow.

FROM golang:1.22 AS build
WORKDIR /src

# Cache module downloads.
COPY go.mod go.sum* ./
RUN go mod download

COPY . .
ENV CGO_ENABLED=0 GOOS=linux GOARCH=amd64
RUN go build -trimpath -ldflags="-s -w -buildid=" -o /out/product-catalog ./cmd/server

# Distroless — no shell, no package manager, no setuid binaries.
FROM gcr.io/distroless/static-debian12:nonroot

WORKDIR /app
COPY --from=build /out/product-catalog /app/product-catalog

USER nonroot:nonroot
EXPOSE 8080 9090
ENTRYPOINT ["/app/product-catalog"]

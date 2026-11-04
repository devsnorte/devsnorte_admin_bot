FROM golang:1.26-bookworm AS builder
WORKDIR /src
COPY go.mod go.sum ./
RUN go mod download
COPY . .
# CGO is required by mattn/go-sqlite3 (whatsmeow session store).
RUN CGO_ENABLED=1 go build -trimpath -ldflags="-s -w" -o /out/wa-bridge .

FROM debian:bookworm-slim
RUN apt-get update \
  && apt-get install -y --no-install-recommends ca-certificates tzdata \
  && rm -rf /var/lib/apt/lists/* \
  && useradd --system --uid 10001 --no-create-home bridge \
  && mkdir /data && chown bridge /data
COPY --from=builder /out/wa-bridge /usr/local/bin/wa-bridge
USER bridge
VOLUME /data
ENV DB_PATH=/data/wa.db
ENTRYPOINT ["/usr/local/bin/wa-bridge"]
CMD ["serve"]

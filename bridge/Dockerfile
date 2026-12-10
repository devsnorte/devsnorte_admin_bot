FROM golang:1.27.5-bookworm AS builder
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
# Static ffmpeg slices animated GIFs/WhatsApp GIFs (mp4) into frames (animated WebP is pure Go). Tag verified on Docker
# Hub; the /ffmpeg path inside the image is from the project's docs and NOT verified here.
COPY --from=mwader/static-ffmpeg:8.1.1 /ffmpeg /usr/local/bin/ffmpeg
ENV FFMPEG_PATH=/usr/local/bin/ffmpeg
USER bridge
VOLUME /data
ENV DB_PATH=/data/wa.db
ENTRYPOINT ["/usr/local/bin/wa-bridge"]
CMD ["serve"]

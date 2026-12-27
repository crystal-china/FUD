# FUD

FUD (File Upload Download) is a minimal file upload and download service written
in Crystal using the standard library. It streams image uploads and file downloads;
other upload types are planned. No framework or database is required.

## Usage

Requires Crystal 1.22.2 or later. No shards are needed.

```sh
shards build
mkdir -p data/files
# Place an image named sample.png in data/files/.
bin/fud
# In another terminal:
curl -I http://127.0.0.1:8080/files/sample.png
```

Configure the service through environment variables, read once at startup:

| Variable | Default | Purpose |
| --- | --- | --- |
| `HOST` | `127.0.0.1` | Listen address |
| `PORT` | `8080` | Listen port |
| `STORAGE_DIR` | `./data` | Storage root |
| `URL_PREFIX` | `/files` | Public URL path prefix, such as `/images` |
| `PUBLIC_BASE_URL` | unset | Enable uploads and set the public origin, e.g. `https://files.example.com` |
| `MAX_UPLOAD_SIZE` | `5242880` | Maximum actual file size in bytes |
| `MAX_REQUEST_SIZE` | file limit + 128 KiB | Maximum entire multipart body, including headers and fields |
| `MAX_UPLOADS` | `4` | Concurrent uploads; excess requests receive `503` without queuing |
| `READ_TIMEOUT` | `30` | Socket read inactivity timeout, seconds |
| `WRITE_TIMEOUT` | `30` | Socket write inactivity timeout, seconds |
| `UPLOAD_TIMEOUT` | `60` | Total upload read deadline, seconds |
| `CACHE_CONTROL` | `public, max-age=0, must-revalidate` | File cache policy, also sent on 304 |
| `SHUTDOWN_TIMEOUT` | `10` | Grace period before closing remaining connections, seconds |
| `WORKERS` | runtime CPU worker count | Maximum parallelism; set `1` for single-threaded execution |

The storage root must exist; its fixed `files/` and `tmp/` subdirectories are
created on startup if missing. Files inside `files/`, including subdirectories,
are public; `tmp/` is private.
Keep storage writable only by the service and trusted administrators.

For example, `URL_PREFIX=/images bin/fud` serves
`./data/files/photo.png` at `/images/photo.png`. The prefix is a URL path, not a
directory or full URL. Changing it does not move files or preserve the previous
URL prefix. Restart to apply changes.

For a Quadlet container, add settings under `[Container]`:

```ini
[Container]
Environment=STORAGE_DIR=/data
Environment=URL_PREFIX=/images
```

Use `EnvironmentFile=` instead if preferred; the application does not parse `.env`
or YAML files. After editing a Quadlet, reload systemd and restart its service.
After editing only its environment file, restart the service.

## API

- `GET <URL_PREFIX>/<path>` downloads a file; `HEAD` returns its headers without a body.
- Missing files, directories and unknown routes return `404`.
- Filenames are handled by the standard library, without custom character or
  length restrictions. Subdirectories, URL-encoded names and hidden files inside
  the public directory can be accessed; directory listing is disabled.
- Paths resolving outside the configured public prefix return `404`.
- Other methods under that prefix return `405` with `Allow: GET, HEAD`.
- Existing `.gz` copies use the standard library's precompressed-file handling;
  automatic SVG/BMP gzip generation is not implemented yet.

With `PUBLIC_BASE_URL` configured, `POST /upload` accepts one multipart field
named `file`. Success returns `201` and JSON with `url`, `size` and `mime_type`.
Errors return JSON with `error`: `400` for invalid input, `413` for excess bytes,
`415` for unsupported types, and `405` for unsupported methods.
Without `PUBLIC_BASE_URL`, the service remains download-only.

```sh
PUBLIC_BASE_URL=https://files.example.com bin/fud
curl -F file=@sample.png http://127.0.0.1:8080/upload
```

Uploads are unauthenticated. Keep the listener private when using an authenticating
reverse proxy; publicly forward only downloads and the authorized upload route.
Upload and download share a listener; no extra container port is required.
The public base URL is never inferred from the request Host header.
The upload deadline is checked between reads; a pending read is also bounded by
`READ_TIMEOUT`. A deadline may therefore overrun by at most one socket read timeout.
The default cache policy revalidates files. For a volume containing only immutable
uploads, use `CACHE_CONTROL='public, max-age=31536000, immutable'`. Previously cached
copies may outlive deletion from the server. ETag/Last-Modified come from filesystem
metadata, without reading file contents or calculating a digest per download.
SIGTERM/SIGINT stop accepting connections and allow this grace period for existing
transfers. Forced closure gives handlers up to one additional second to clean up.
SIGKILL, power loss or a filesystem failure can leave private `tmp/` files; remove
orphans only while the service is stopped. No automatic deletion policy is enabled.
Only `src/server.cr` changes runtime parallelism and installs signal handlers.
Requiring `fud` as a shard does not start a listener or change the host runtime.

## Saving Uploads

The storage helper accepts any readable `IO`, including non-seekable streams:

```crystal
upload = FUD::Upload.save(source, directory: "./data", max_size: 1024 * 1024)
puts upload.path      # Final path inside data/files/.
puts upload.size      # Actual bytes received.
puts upload.mime_type # Detected MIME type.
```

The storage root's `tmp/` and `files/` directories must already exist. The helper
streams into a private temporary file, checks the actual size and detected type,
then closes and publishes the complete file under a generated name. The caller
does not manage temporary files and remains responsible only for the source IO.

JPEG, PNG, GIF, WebP, AVIF, BMP and TIFF are stored unchanged, with an extension
chosen from the detected type. Empty, unknown and SVG content is rejected.
Detection checks file signatures, not complete image validity. The caller must
provide `max_size` in bytes; the example's 1 MiB limit is not a service default.
Reading stops after at most `max_size + 1` bytes, so excess data is rejected
without buffering the entire upload or writing an unlimited file.

Publication uses a hard link on the same filesystem, then removes the temporary
name. This does not copy image data and cannot overwrite an existing name; a
collision raises an error. Both directories must be on the same filesystem.
Failures close and remove the temporary file; successful saves return the final
path without requiring a callback or a separate publish operation. Random names
are distributed over three prefix directories, created only when needed.

## Development

### Container

```sh
podman build -t localhost/fud:latest -f Containerfile .
podman run --rm --name fud -p 127.0.0.1:8080:8080 \
  -e HOST=0.0.0.0 -e PUBLIC_BASE_URL=http://127.0.0.1:8080 \
  -v fud_data:/app/data localhost/fud:latest
```

The image is a static binary running as UID/GID 65532. A fresh named volume copies
the image's writable data directory on first use. Reuse the same volume on upgrade;
pre-existing volumes must be writable by that UID (rootless UID mappings apply).
In a shared Pod, keep HOST=127.0.0.1 and publish only the gateway port, not FUD's port.
The image intentionally has no shell, curl, TLS listener or operating-system tools.
Terminate HTTPS at your proxy. Override `CRYSTAL_IMAGE` at build time to pin a builder.

`bash scripts/build_images.sh` builds AMD64 and ARM64 images and a local manifest;
it does not push. Building a foreign architecture needs an already configured
binfmt/QEMU environment. Pass `amd64` or `arm64` to build only one architecture.
`IMAGE` and `VERSION` select the repository and tag. The script prints the explicit
manifest push command after all requested builds succeed. Authenticate to GHCR
with a persistent Podman authfile before publishing.

```sh
crystal spec
```

### Performance baseline

Build the server and benchmark in release mode. Use a separate server process and
an isolated test volume: mixed mode permanently saves test uploads.

```sh
crystal build --release src/server.cr -o bin/fud
crystal build --release scripts/benchmark.cr -o bin/benchmark
CONCURRENCY=4 REQUESTS=200 bin/benchmark http://127.0.0.1:8080 /files/sample.png
# Add a real image as the third argument for 20% uploads:
CONCURRENCY=4 REQUESTS=200 bin/benchmark http://127.0.0.1:8080 /files/sample.png sample.png
```

Repeat with small/near-limit files and WORKERS=1 versus multiple workers. Record
CPU model, Crystal/version/flags, file size, warm/cold OS cache, proxy chain and
concurrency. Use `/usr/bin/time -v bin/fud` for peak RSS and CPU, and inspect
`/proc/PID/fd` for descriptor counts. Client results report throughput, p95/p99 and
errors; loopback numbers are not WAN or production capacity estimates.

## Contributing

1. Fork it (<https://github.com/crystal-china/FUD/fork>)
2. Create your feature branch (`git checkout -b my-new-feature`)
3. Commit your changes (`git commit -am 'Add some feature'`)
4. Push to the branch (`git push origin my-new-feature`)
5. Create a new Pull Request

## Contributors

- [Billy.Zheng](https://github.com/zw963) - creator and maintainer

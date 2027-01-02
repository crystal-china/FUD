# FUD

FUD (File Upload Download) is a minimal file upload and download service written
in Crystal using the standard library. It streams arbitrary file uploads and
downloads. No framework or database is required.

## Usage

Requires Crystal 1.22.2 or later. Run `shards install` to install `mime_guess`.

For local co-development before publishing the shard, use an ignored
`shard.override.yml` pointing `mime_guess` to `../mime_guess`. Do not commit a
lockfile containing this local path. After publishing, remove the override and
run `shards update mime_guess` to generate the Git-based lockfile.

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
| `DOWNLOAD_PREFIX` | `/files` | Download URL path prefix, such as `/images`; an explicit empty value or `/` serves downloads at the root |
| `DOWNLOAD_BASE_URL` | unset | Optional base URL for returned download URLs, e.g. `https://files.example.com`; may include a port and path |
| `MAX_UPLOAD_SIZE` | `5242880` | Maximum actual file size in bytes |
| `MAX_UPLOADS` | `16` | Concurrent uploads; excess requests receive `503` without queuing |
| `READ_TIMEOUT` | `30` | Socket read inactivity timeout, seconds |
| `WRITE_TIMEOUT` | `30` | Socket write inactivity timeout, seconds |
| `UPLOAD_TIMEOUT` | `60` | Total upload read deadline, seconds |
| `CACHE_CONTROL` | `public, max-age=0, must-revalidate` | File cache policy, also sent on 304 |
| `SHUTDOWN_TIMEOUT` | `5` | Grace period before closing remaining connections, seconds |
| `WORKERS` | runtime CPU worker count | Maximum parallelism; set `1` for single-threaded execution |

The file limit must be positive. The entire multipart body is limited to the file
limit plus 128 KiB for headers, boundaries and other multipart overhead.

The storage root and its fixed `files/` and `tmp/` subdirectories are created on
startup if missing, including any missing parent directories. Startup fails if
the path cannot be created, for example because of permissions or an existing
file. Files inside `files/`, including subdirectories, are public; `tmp/` is private.
Keep storage writable only by the service and trusted administrators.

For example, `DOWNLOAD_PREFIX=/images bin/fud` serves
`./data/files/photo.png` at `/images/photo.png`. The prefix is a URL path, not a
directory or full URL. A missing leading slash is added and trailing slashes are
removed; `images` and `/images/` both use `/images`. Surrounding whitespace is
trimmed and the configured path is normalized once at startup. An unset
`DOWNLOAD_PREFIX` uses `/files`. An explicit empty value, whitespace-only value or `/`
serves downloads at the root: `./data/files/photo.png` becomes `/photo.png`.
Storage directories do not change; `/upload` remains reserved for the upload API.
A blank `DOWNLOAD_BASE_URL` is treated as unset. Otherwise surrounding whitespace
is removed, the standard library's `URI.normalize` is applied once at startup,
and trailing slashes are removed. Use a valid HTTP(S) base URL; normalization does
not enforce an HTTP(S) scheme.
Changing it does not move files or preserve the previous
URL prefix. Restart to apply changes.

For a Quadlet container, add settings under `[Container]`:

```ini
[Container]
Environment=STORAGE_DIR=/data
Environment=DOWNLOAD_PREFIX=/images
```

Use `EnvironmentFile=` instead if preferred; the application does not parse `.env`
or YAML files. After editing a Quadlet, reload systemd and restart its service.
After editing only its environment file, restart the service.

## API

- `GET <DOWNLOAD_PREFIX>/<path>` downloads a file; with `DOWNLOAD_PREFIX=/`, use `GET /<path>`.
  `HEAD` returns its headers without a body.
- Single byte ranges are supported. Multiple ranges are ignored and use a normal
  full-file response; conditional requests can still return `304`.
- Full and single-range downloads send only their declared length. If a file ends
  early, the connection closes instead of being reused for another response.
- Missing files, directories and unknown routes return `404`.
- Filenames are handled by the standard library, without custom character or
  length restrictions. Subdirectories, URL-encoded names and hidden files inside
  the public directory can be accessed; directory listing is disabled.
- Downloads accept paths with or without the configured prefix: `/files/photo.png`
  and `/photo.png` both read the same public file when the prefix is `/files`.
  The standard library handles file path decoding and normalization.
- Other methods on download paths return `405` with `Allow: GET, HEAD`.
- Existing `.gz` copies use the standard library's precompressed-file handling;
  automatic SVG/BMP gzip generation is not implemented yet.

Each `POST /upload` request must contain exactly one multipart field named `file`,
containing the file to upload. Requests containing additional parts are rejected
with `400` (`{"error":"Invalid multipart upload"}`), and any file saved for that
request is removed. Clients upload multiple files using separate requests and
handle each result independently.
`MAX_UPLOAD_SIZE` limits file bytes; the entire request is limited to that size
plus 128 KiB.
Oversized `Content-Length` is rejected before reading; chunked requests are bounded
by actual bytes consumed.

Success returns `201` with `url`, `size` and `mime_type`. Errors return JSON with
`error`: `400` for invalid input, `408` for upload timeouts, `413` for excess bytes,
`405` for unsupported methods, and `503` when all upload slots are occupied
(with `Retry-After: 1`). Failed requests clean up their saved file and
abort body reads without draining the remainder. Error responses close the
connection; successful uploads retain normal keep-alive behavior.

With `DOWNLOAD_BASE_URL`, `url` is a complete download URL. Without it, `url` is
a path such as `/files/a/b/c/example.png`. Uploads work in both cases.

```sh
DOWNLOAD_BASE_URL=https://files.example.com bin/fud
curl -F file=@sample.png http://127.0.0.1:8080/upload
```

Uploads are unauthenticated. Keep the listener private when using an authenticating
reverse proxy; publicly forward only downloads and the authorized upload route.
Upload and download share a listener; no extra container port is required.
The public base URL is never inferred from the request Host header.
The upload deadline is checked before and after reads and potentially blocking
`peek`/`skip` operations. Operations within a previously peeked HTTP body buffer
sample the clock every 256 checkpoints; abort errors and byte limits are checked
every time. A final deadline check runs before accepting an upload.
The buffered fast path assumes the standard HTTP body stack and exclusive body
consumption; other source types retain per-operation deadline checks.
`READ_TIMEOUT` limits socket read inactivity. Neither check can interrupt an
ongoing body IO operation, including a slowly supplied chunk header.

The default cache policy revalidates files. For a volume containing only immutable
uploads, use `CACHE_CONTROL='public, max-age=31536000, immutable'`. Previously cached
copies may outlive deletion from the server. ETag/Last-Modified come from filesystem
metadata, without reading file contents or calculating a digest per download.
SIGTERM/SIGINT stop accepting connections and allow this grace period for existing
transfers. Forced closure gives handlers up to one additional second to clean up.
With Podman, `StopTimeout` must exceed `SHUTDOWN_TIMEOUT`, with extra time for
connection closure and cleanup. Increase it too when raising `SHUTDOWN_TIMEOUT`.
SIGKILL, power loss or a filesystem failure can leave private `tmp/` files; remove
orphans only while the service is stopped. No automatic deletion policy is enabled.
Only `src/server.cr` changes runtime parallelism and installs signal handlers.
Requiring `fud` as a shard does not start a listener or change the host runtime.

## Saving Uploads

The storage helper accepts any readable `IO`, including non-seekable streams:

```crystal
upload = FUD::SavedFile.from_io(
  source,
  directory: "./data",
  max_size: 1024 * 1024,
  filename: "photo.png",
)
puts upload.path      # Final path inside data/files/.
puts upload.size      # Actual bytes received.
puts upload.mime_type # MIME type from the filename extension.
```

When using this helper without `FUD.server`, the storage root's `tmp/` and `files/`
directories must already exist. The helper
streams into a private temporary file, checks the actual size,
then closes and publishes the complete file under a generated name. The caller
does not manage temporary files and remains responsible only for the source IO.

Files are stored unchanged, including empty files. MIME guessing is delegated to
[crystal-china/mime_guess](https://github.com/crystal-china/mime_guess):

- A filename with an extension keeps that extension, lowercased, whether or not
  it is in the bundled map. Unknown extensions use `application/octet-stream`
  without content detection; they are not renamed to `.bin`.
  Consecutive known suffixes such as `.tar.gz` or `.pdf.zip` are kept together;
  MIME lookup still uses the last extension. Collection stops at an unknown suffix.
  Extensions over 64 bytes (including dots) are rejected with HTTP 400, not truncated.
- A filename without an extension triggers up to 4 KiB of header detection after
  receiving the complete file. A matching extension is chosen from the same map;
  unrecognized content uses `.bin` and `application/octet-stream`.

For example, `photo.PNG` becomes a generated `.png` name; a nameless PNG gets
`.png` too. `archive.zip` keeps `.zip` and uses `application/zip`.
`data.myformat` keeps `.myformat` and uses `application/octet-stream`.
`archive.tar.gz` becomes a generated `.tar.gz` name and uses `application/gzip`;
`report.final.pdf` becomes a generated `.pdf` name.
The original filename is not used as a storage path, and client-declared MIME
types are ignored. Upload responses and downloads use the shard's mappings,
independent of the operating system's MIME database. FUD maintains no MIME table
or detector of its own.

Downloads set `Content-Disposition: inline` for JPEG, PNG, GIF, WebP, AVIF, BMP,
TIFF and audio/video MIME types. All other types, including HTML, SVG, XML,
JavaScript, PDF and unknown files, use `attachment`. GET, HEAD and Range responses
use the same policy. This does not change stored filenames or preserve original
download names, and does not introduce a preview/download query parameter.

This is not file validation: types are guessed, not verified or sanitized.
Applications are responsible for upload policy; do not serve untrusted uploads
from an origin containing sensitive application data.

The caller must
provide `max_size` in bytes; the example's 1 MiB limit is not a service default.
Reading stops after at most `max_size + 1` bytes, so excess data is rejected
without buffering the entire upload or writing an unlimited file.

Publication uses a hard link on the same filesystem, then removes the temporary
name. This does not copy file data and cannot overwrite an existing name; a
collision raises an error. Both directories must be on the same filesystem.
Failures close and remove the temporary file; successful saves return the final
path without requiring a callback or a separate publish operation. Random names
are distributed over three prefix directories, created only when needed.

## Development

### Container

```sh
# Build locally without publishing (run on an AMD64 Linux host).
IMAGE=localhost/fud bash scripts/build_images.sh amd64
podman run --rm --name fud -p 127.0.0.1:8080:8080 \
  -e HOST=0.0.0.0 -e STORAGE_DIR=/app/data \
  -e DOWNLOAD_BASE_URL=http://127.0.0.1:8080 \
  -v fud_data:/app/data localhost/fud:latest-amd64
```

The shared packager creates a scratch image containing the static binary, CA
certificates and timezone data. It does not set a container USER; use rootless
Podman as usual. FUD creates its storage root and subdirectories on startup.
Reuse the same named volume on upgrade to preserve uploaded files.
In a shared Pod, keep HOST=127.0.0.1 and publish only the gateway port, not FUD's port.
The image has no shell, curl, TLS listener or operating-system tools.
Terminate HTTPS at your proxy.

The pinned `build_scripts` submodule compiles and packages the binaries. AMD64 is
compiled natively; ARM64 is cross-compiled on the host and linked in the target environment.
ARM64 linking needs an already configured binfmt/QEMU environment. Each binary is
packaged by `build_scripts/bin/crystal_package_image`; FUD has no separate Containerfile.
Pass service settings through Podman or Quadlet environment variables.

```sh
git submodule update --init build_scripts
bash scripts/build_images.sh           # Both architectures, local only.
bash scripts/build_images.sh arm64     # One architecture, local only.

podman login ghcr.io
bash scripts/crystal_publish_image.sh          # Publish latest.
bash scripts/crystal_publish_image.sh 0.1.0    # Publish 0.1.0, not latest.
```

The publishing script builds both architectures, assembles a manifest, and pushes
`ghcr.io/crystal-china/fud:VERSION` only after both builds succeed. `IMAGE` overrides
the destination repository. Set `REGISTRY_AUTH_FILE` if using a persistent custom
Podman authfile. After the first GHCR publication, make the package public to allow
anonymous deployment pulls.

Website's Quadlet can use one address on either architecture:

```ini
Image=ghcr.io/crystal-china/fud:latest
```

The current build still uses Alpine/musl without the experimental GC patch. See
[the GC investigation](docs/alpine-gc-investigation.md) for the known performance
differences; this publishing workflow does not resolve them.

```sh
crystal spec
```

### Performance baseline

See [measured benchmarks and reproduction instructions](docs/benchmarks.md) for
cross-server results, the TCP_NODELAY improvement and the Alpine build regression.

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

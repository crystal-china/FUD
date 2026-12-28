# FUD

FUD (File Upload Download) is a minimal file upload and download service written
in Crystal. The HTTP API currently supports streaming downloads only. A separate
storage API can save images; other upload types are planned. Both use the Crystal
standard library.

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

Planned upload API (not implemented): `POST /upload` on a separate, internal
listener, accepting one multipart file field named `file`. Success returns
`201` and JSON such as `{"url":"https://images.example.com/files/generated.png"}`.
The public download listener does not provide this route. The public base URL
will be configured explicitly, not inferred from the request Host header.

## Saving Uploads

The storage helper accepts any readable `IO`, including non-seekable streams:

```crystal
upload = FUD::SavedFile.from_io(source, directory: "./data", max_size: 1024 * 1024)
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
path without requiring a callback or a separate publish operation. The HTTP
upload endpoint is still not implemented.

## Development

```sh
crystal spec
```

## Contributing

1. Fork it (<https://github.com/crystal-china/FUD/fork>)
2. Create your feature branch (`git checkout -b my-new-feature`)
3. Commit your changes (`git commit -am 'Add some feature'`)
4. Push to the branch (`git push origin my-new-feature`)
5. Create a new Pull Request

## Contributors

- [Billy.Zheng](https://github.com/zw963) - creator and maintainer

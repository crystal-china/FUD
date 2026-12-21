# image_server

A minimal image upload and download service written in Crystal.
Currently supports streaming downloads only, using the Crystal standard library.

## Usage

Requires Crystal 1.22.2 or later. No shards are needed.

```sh
shards build
mkdir -p data/files
# Place an image named sample.png in data/files/.
bin/image_server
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

For example, `URL_PREFIX=/images bin/image_server` serves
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

## Development

```sh
crystal spec
```

## Contributing

1. Fork it (<https://github.com/zw963/image_server/fork>)
2. Create your feature branch (`git checkout -b my-new-feature`)
3. Commit your changes (`git commit -am 'Add some feature'`)
4. Push to the branch (`git push origin my-new-feature`)
5. Create a new Pull Request

## Contributors

- [Billy.Zheng](https://github.com/zw963) - creator and maintainer

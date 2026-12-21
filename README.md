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

Configure `STORAGE_DIR` (default `./data`), `HOST` (default `127.0.0.1`),
and `PORT` (default `8080`) through environment variables.
The storage directory must exist. Only its `files/` subdirectory is public;
directory listing is disabled. Do not place private files or symlinks there.

## API

- `GET /files/<name>` downloads a file; `HEAD` returns its headers without a body.
- Missing files, directories and unknown routes return `404`.
- Other methods on `/files/` paths return `405` with `Allow: GET, HEAD`.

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

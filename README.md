# image_server

A minimal image upload and download service written in Crystal.
Currently supports streaming downloads only, using the Crystal standard library.

## Usage

Requires Crystal 1.22.2 or later. No shards are needed.

```sh
shards build
mkdir -p data
# Place an image named sample.png in data/.
bin/image_server
# In another terminal:
curl -I http://127.0.0.1:8080/sample.png
```

Configure `STORAGE_DIR` (default `./data`), `HOST` (default `127.0.0.1`),
and `PORT` (default `8080`) through environment variables.
The storage directory must exist. Use a dedicated directory containing only
files intended for public access; directory listing is disabled.

See [TODO.md](TODO.md) for the scope, deployment plan, and small implementation steps.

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

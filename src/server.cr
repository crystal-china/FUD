require "./fud"

directory = ENV.fetch("STORAGE_DIR", "./data")
url_prefix = ENV.fetch("URL_PREFIX", "/files").rstrip('/')
host = ENV.fetch("HOST", "127.0.0.1")
port = ENV.fetch("PORT", "8080").to_i
max_upload_size = ENV.fetch("MAX_UPLOAD_SIZE", "5242880").to_i64

server = FUD.server(
  directory,
  url_prefix: url_prefix,
  public_base_url: ENV["PUBLIC_BASE_URL"]?,
  max_upload_size: max_upload_size,
  max_request_size: ENV.fetch("MAX_REQUEST_SIZE", (max_upload_size + 128 * 1024).to_s).to_i64,
  max_uploads: ENV.fetch("MAX_UPLOADS", "4").to_i,
  upload_timeout: ENV.fetch("UPLOAD_TIMEOUT", "60").to_i.seconds,
  read_timeout: ENV.fetch("READ_TIMEOUT", "30").to_i.seconds,
  write_timeout: ENV.fetch("WRITE_TIMEOUT", "30").to_i.seconds,
  cache_control: ENV.fetch("CACHE_CONTROL", "public, max-age=0, must-revalidate"),
)
address = server.bind_tcp(host, port)

Signal::INT.trap { server.close }
Signal::TERM.trap { server.close }

puts "Serving #{File.expand_path(File.join(directory, "files"))} at http://#{address}#{URI.encode_path(url_prefix)}/"
server.listen

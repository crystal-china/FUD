require "./fud"

directory = ENV.fetch("STORAGE_DIR", FUD::DEFAULT_STORAGE_DIR)
url_prefix = ENV.fetch("URL_PREFIX", FUD::DEFAULT_URL_PREFIX)
max_upload_size = ENV.fetch("MAX_UPLOAD_SIZE", FUD::DEFAULT_MAX_UPLOAD_SIZE.to_s).to_i64
max_request_size = ENV.fetch("MAX_REQUEST_SIZE", (max_upload_size + FUD::DEFAULT_REQUEST_OVERHEAD).to_s).to_i64

server = FUD.server(
  directory,
  url_prefix: url_prefix,
  public_base_url: ENV["PUBLIC_BASE_URL"]?,
  max_upload_size: max_upload_size,
  max_request_size: max_request_size,
)

address = server.bind_tcp(
  host: ENV.fetch("HOST", "127.0.0.1"),
  port: ENV.fetch("PORT", "8080").to_i
)

Signal::INT.trap { server.close }
Signal::TERM.trap { server.close }

puts "Serving #{File.expand_path(File.join(directory, "files"))} at http://#{address}"
server.listen
